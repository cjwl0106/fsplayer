/*
 * FSSDLAudioQueueController.m
 *
 * Copyright (c) 2013-2014 Bilibili
 * Copyright (c) 2013-2014 Zhang Rui <bbcallen@gmail.com>
 * Copyright (c) 2019 debugly <qianlongxu@gmail.com>
 *
 * based on https://github.com/kolyvan/kxmovie
 *
 * This file is part of FSPlayer.
 *
 * FSPlayer is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * FSPlayer is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with FSPlayer; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA
 */

#import "FSSDLAudioQueueController.h"
#import "FSSDLAudioKit.h"
#import "ijksdl_log.h"
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>  /* CACurrentMediaTime，输出停摆心跳用单调钟 */
#include "ijksdl/ijksdl_aout.h"

#define kIJKAudioQueueNumberBuffers (3)

/// 输出停摆判定阈值（秒）：缓冲区总时长约 3 * samples / freq（一般 60~180ms），
/// 正常播放下 callback 被系统以缓冲区粒度持续驱动；audio session 中断（来电/
/// Siri/其他组件抢占）期间 mediaserverd 停止拉数据，callback 静默。0.5s 静默
/// 即可断定停摆，远小于 realtime-drop 阈值（默认 3s），保证 read_thread 停止
/// 喂包在包队列堆积触发 flush 之前生效。注意：蓝牙等路由切换由系统自动重
/// 路由，session 保持 active，不会造成停摆，无需处理。
#define kOutputStallThreshold 0.5

@interface FSSDLAudioQueueWeakHolder : NSObject
@property (nonatomic, weak) FSSDLAudioQueueController *controller;
@end

@implementation FSSDLAudioQueueWeakHolder
- (void)dealloc {
    ALOGD("FSSDLAudioQueueWeakHolder dealloc\n");
}
@end

@implementation FSSDLAudioQueueController {
    AudioQueueRef _audioQueueRef;
    AudioQueueBufferRef _audioQueueBufferRefArray[kIJKAudioQueueNumberBuffers];
    _Atomic(BOOL) _isPaused;
    _Atomic(BOOL) _isStopped;

    volatile BOOL _isAborted;
    NSRecursiveLock *_lock;

    __weak FSSDLAudioQueueWeakHolder *_weakHolder;

    // ── 输出停摆检测（事件驱动，无定时器）──
    // 最近一次 render callback 被系统驱动的时间（单调钟，秒）。
    // callback 运行在系统的 AudioQueue 线程，观察者运行在任意线程，
    // 单调递增的时间戳读写无需加锁（读到旧值最多晚一个缓冲区周期）
    volatile double _lastRenderCallbackAt;
    /// 自愈进行中标记（防通知重入；恢复动作可能由多个通知并发触发）
    BOOL _isRecovering;
}
@synthesize automaticallySetupAudioSession = _automaticallySetupAudioSession;

- (BOOL)isSupportAudioSpec:(FSAudioSpec *)aSpec err:(NSError *__autoreleasing *)outErr
{
    if (aSpec == NULL) {
        if (outErr) {
            *outErr = [NSError errorWithDomain:@"fsplayer.audioqueue" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Spec is nil"}];
        }
        return NO;
    }
    
    if (aSpec.format != FSAudioSpecS16) {
        if (outErr) *outErr = [NSError errorWithDomain:@"fsplayer.audioqueue" code:2 userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"unsupported format %d", (int)aSpec.format]}];
        return NO;
    }
    
    if (aSpec.channels > 2) {
        if (outErr) *outErr = [NSError errorWithDomain:@"fsplayer.audioqueue" code:3 userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"unsupported channels %d", (int)aSpec.channels]}];
        return NO;
    }
    
    /* Get the current format */
    AudioStreamBasicDescription streamDescription = {0};
    FSSDLGetAudioStreamBasicDescriptionFromSpec(aSpec, &streamDescription);
    
    FSSDLCalculateAudioSpec(aSpec);
    
    if (aSpec.size == 0) {
        if (outErr) *outErr = [NSError errorWithDomain:@"fsplayer.audioqueue" code:4 userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"unexcepted audio spec size,format %d,channels %d,samples %d", (int)aSpec.format, (int)aSpec.channels,(int)aSpec.samples]}];
        return NO;
    }
    
    FSSDLAudioQueueWeakHolder *weakHolder = [[FSSDLAudioQueueWeakHolder alloc] init];
    weakHolder.controller = self;
    
    // WeakHolder引用计数+1
    void *retainWeakHolder = (void *)CFRetain((__bridge CFTypeRef)weakHolder);
    /* Set the desired format */
    AudioQueueRef audioQueueRef;
    OSStatus status = AudioQueueNewOutput(&streamDescription,
                                          FSSDLAudioQueueOuptutCallback,
                                          retainWeakHolder,
                                          NULL,
                                          kCFRunLoopCommonModes,
                                          0,
                                          &audioQueueRef);
    if (status != noErr) {
        CFRelease(retainWeakHolder);
        if (outErr) *outErr = [NSError errorWithDomain:@"fsplayer.audioqueue" code:5 userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"AudioQueueNewOutput failed:%d",status]}];
        return NO;
    }
    
    UInt32 propValue = 1;
    AudioQueueSetProperty(audioQueueRef, kAudioQueueProperty_EnableTimePitch, &propValue, sizeof(propValue));
    propValue = 1;
    AudioQueueSetProperty(audioQueueRef, kAudioQueueProperty_TimePitchBypass, &propValue, sizeof(propValue));
    propValue = kAudioQueueTimePitchAlgorithm_Spectral;
    AudioQueueSetProperty(audioQueueRef, kAudioQueueProperty_TimePitchAlgorithm, &propValue, sizeof(propValue));
    
    _isPaused = YES;
    for (int i = 0; i < kIJKAudioQueueNumberBuffers; i++) {
        AudioQueueBufferRef buffer = NULL;
        status = AudioQueueAllocateBuffer(audioQueueRef, aSpec.size, &buffer);
        if (status == noErr && (!buffer || !buffer->mAudioData))
            status = kAudioQueueErr_InvalidBuffer;
        if (status == noErr) {
            buffer->mAudioDataByteSize = aSpec.size;
            memset(buffer->mAudioData, 0, aSpec.size);
            status = AudioQueueEnqueueBuffer(audioQueueRef, buffer, 0, NULL);
        }
        if (status != noErr) {
            if (outErr) *outErr = [NSError errorWithDomain:@"fsplayer.audioqueue" code:7 userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"AudioQueue buffer setup failed:%d",status]}];
            goto fail;
        }
        _audioQueueBufferRefArray[i] = buffer;
    }

    _spec = aSpec;
    _isStopped = NO;
    status = AudioQueueStart(audioQueueRef, NULL);
    _isPaused = status != noErr;
#if TARGET_OS_IOS
    // iOS can deny playback while prepare finishes in the background. Keep
    // the negotiated format and buffers so play can start this queue on resume.
    if (status == AVAudioSessionErrorCodeCannotStartPlaying ||
        status == AVAudioSessionErrorCodeUnspecified) {
        ALOGW("AudioQueueStart deferred (%d)\n", (int)status);
        status = noErr;
    }
#endif
    if (status != noErr) {
        if (outErr) *outErr = [NSError errorWithDomain:@"fsplayer.audioqueue" code:6 userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"AudioQueueStart failed:%d",status]}];
        goto fail;
    }

    _lock = [[NSRecursiveLock alloc] init];
    _weakHolder = weakHolder;
    _audioQueueRef = audioQueueRef;
    _lastRenderCallbackAt = CACurrentMediaTime();

    [self observeAudioSessionEvents];

    return YES;

fail:
    AudioQueueDispose(audioQueueRef, true);
    CFRelease(retainWeakHolder);
    _spec = nil;
    return NO;
}

// MARK: - 音频输出自愈（事件驱动，无轮询）

/// 订阅 audio session 事件通知（第二道保险；FSPlayer 层已有中断处理，
/// 此层仅在 wrapper 未处理/未注册时生效，恢复前有心跳门槛，通路正常时
/// 是 no-op）：
/// - 来电/Siri 中断：Interruption（ended 时恢复，不要求 shouldResume：
///   「其他 App 抢占音频后自己退后台」等场景 ended 不带 shouldResume 标志，
///   系统不会再补发，不恢复则心跳永久停摆）
/// - 回前台：didBecomeActive 时恢复（对方 App 带音频在后台持续播放时，
///   interruption ended 通知可能整条不来，回前台是最后一个可靠的恢复时机）
/// - mediaserverd 重启：MediaServicesWereReset（AudioQueue 已整体失效，
///   停摆检测救不了它——对死掉的 queue 调 Stop/Start 不会成功，必须整条
///   通知上层重建；此处仅重置心跳并重开 session）
/// 路由切换（蓝牙拔插等）由系统自动重路由、session 保持 active，不在此列。
/// 通知覆盖不到的停摆场景由上层 read_thread 通过 isOutputAlive 兜底观察。
- (void)observeAudioSessionEvents
{
#if TARGET_OS_IOS
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    __weak typeof(self) weakSelf = self;

    [nc addObserverForName:AVAudioSessionInterruptionNotification
                    object:nil queue:nil
               usingBlock:^(NSNotification *note) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        UInt32 type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntValue];
        if (type == AVAudioSessionInterruptionTypeEnded) {
            // 不再要求 shouldResume：recoverIfStalled 有心跳门槛，
            // 通路正常时是 no-op，宽触发无副作用
            ALOGI("FSSDLAudioQueue: interruption ended, recovering\n");
            [strongSelf recoverIfStalled];
        }
    }];

    [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil queue:nil
               usingBlock:^(NSNotification *note) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf recoverIfStalled];
    }];

    [nc addObserverForName:AVAudioSessionMediaServicesWereResetNotification
                    object:nil queue:nil
               usingBlock:^(NSNotification *note) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        ALOGE("FSSDLAudioQueue: media services were reset, audio pipeline must be rebuilt\n");
        // AudioServer 守护进程重启后本进程所有 AudioQueue/AudioUnit 都已失效，
        // 任何 Start/Stop 都是 no-op 或报错；重置心跳避免上层基于陈旧时间戳
        // 做停摆判断，由上层（ffplay 感知 isOutputAlive 持续为否）触发重建
        strongSelf->_lastRenderCallbackAt = CACurrentMediaTime();
        NSError *error = nil;
        if (strongSelf->_automaticallySetupAudioSession) {
            [[AVAudioSession sharedInstance] setActive:YES error:&error];
            if (error) {
                ALOGE("FSSDLAudioQueue: reset recovery setActive(YES) failed: %s\n",
                      [[error localizedDescription] UTF8String]);
            }
        }
    }];
#endif
}

/// 尝试恢复输出。由中断结束通知触发；停摆判定仍以心跳为准，通知到达但
/// 通路实际还活着（或已暂停/停止）则直接跳过，避免误操作。
- (void)recoverIfStalled
{
    if (!_audioQueueRef || _isStopped || _isPaused || _isRecovering) {
        return;
    }
    if (CACurrentMediaTime() - _lastRenderCallbackAt < kOutputStallThreshold) {
        return;
    }

    _isRecovering = YES;
    [self synchronized:^{
        if (!_audioQueueRef || _isStopped || _isPaused) {
            _isRecovering = NO;
            return;
        }
        // 1. 重新激活 audio session（中断/路由切换后 session 可能处于
        //    inactive 状态，不重新激活 mediaserverd 不会恢复拉数据）
        if (_automaticallySetupAudioSession) {
            NSError *error = nil;
            [[AVAudioSession sharedInstance] setActive:YES error:&error];
            if (error) {
                ALOGE("FSSDLAudioQueue: recover setActive(YES) failed: %s\n", [[error localizedDescription] UTF8String]);
            }
        }
        // 2. 重启输出队列：AudioQueueStop(urgent) 后缓冲区全部脱队，
        //    必须先重新入队再 Start，否则 callback 无 buffer 可拉，
        //    会陷入「恢复→又停摆」循环。失败（如会话仍被压制）时保持
        //    心跳为旧值，上层 read_thread 的 isOutputAlive 兜底继续观察
        OSStatus status = AudioQueueStop(_audioQueueRef, true);
        if (status == noErr) {
            for (int i = 0; i < kIJKAudioQueueNumberBuffers; i++) {
                AudioQueueBufferRef buf = _audioQueueBufferRefArray[i];
                if (buf && buf->mAudioData) {
                    buf->mAudioDataByteSize = _spec.size;
                    memset(buf->mAudioData, _spec.silence, _spec.size);
                    AudioQueueEnqueueBuffer(_audioQueueRef, buf, 0, NULL);
                }
            }
            status = AudioQueueStart(_audioQueueRef, NULL);
        }
        if (status == noErr) {
            _lastRenderCallbackAt = CACurrentMediaTime();
            ALOGI("FSSDLAudioQueue: audio output recovered\n");
        } else {
            ALOGE("FSSDLAudioQueue: recover AudioQueue restart failed (%d)\n", (int)status);
        }
        _isRecovering = NO;
    }];
}

/// 协议查询：输出通路是否仍被系统驱动（单调钟心跳判断）。
/// 供上层 read_thread 兜底：通知覆盖不到的停摆场景下停止喂包，
/// 阻止包队列堆积触发 [RealtimeDrop] flush（花屏）。
- (BOOL)isOutputAlive
{
    if (!_audioQueueRef || _isStopped) {
        return YES;  // 已停止/未创建时不算停摆，上层自有状态机处理
    }
    if (_isPaused) {
        return YES;  // 暂停是上层主动行为，不喂包是正常状态
    }
    // 恢复刚完成时心跳已刷新；恢复持续失败时心跳停在旧值 → 持续返回 NO
    return (CACurrentMediaTime() - _lastRenderCallbackAt) < kOutputStallThreshold;
}

- (void)dealloc
{
    [self close];
}

- (void)play
{
    [self synchronized:^{
        if (!_audioQueueRef) {
            return;
        }
        if (_isStopped) {
            return;
        }
        
        if (self.spec.callback) {
            self.spec.callback(self.spec.userdata, NULL, 0);
        }
        
#if TARGET_OS_IOS
        if (_automaticallySetupAudioSession) {
            NSError *error = nil;
            [[AVAudioSession sharedInstance] setActive:YES error:&error];
            if (error) {
                NSString *msg = [error localizedDescription];
                if (!msg) {
                    msg = @"unknown";
                }
                ALOGE("AVAudioSession.setActive(YES) failed: %s\n", [msg UTF8String]);
            }
        }
#endif
        OSStatus status = AudioQueueStart(_audioQueueRef, NULL);
        _isPaused = status != noErr;
        if (status != noErr) {
            ALOGE("AudioQueueStart failed (%d)\n", (int)status);
        }
        _lastRenderCallbackAt = CACurrentMediaTime();
    }];
}

- (void)pause
{
    [self synchronized:^{
        if (!_audioQueueRef) {
            return;
        }
        if (_isStopped) {
            return;
        }
        
        _isPaused = YES;
        OSStatus status = AudioQueuePause(_audioQueueRef);
        if (status != noErr) {
            ALOGE("AudioQueuePause failed (%d)\n", (int)status);
        }
        // 暂停后 callback 可能仍被驱动出静音，心跳照常刷新；
        // isOutputAlive 对 _isPaused 直接返回 YES，无需特殊处理
    }];
}

- (void)flush
{
    [self synchronized:^{
        if (!_audioQueueRef) {
            return;
        }
        if (_isStopped) {
            return;
        }
        
        if (_isPaused == YES) {
            for (int i = 0; i < kIJKAudioQueueNumberBuffers; i++)
            {
                if (_audioQueueBufferRefArray[i] && _audioQueueBufferRefArray[i]->mAudioData) {
                    _audioQueueBufferRefArray[i]->mAudioDataByteSize = _spec.size;
                    memset(_audioQueueBufferRefArray[i]->mAudioData, 0, _spec.size);
                }
            }
        } else {
            AudioQueueFlush(_audioQueueRef);
        }
    }];
}

- (void)stop
{
    [self synchronized:^{
        if (!_audioQueueRef) {
            return;
        }
        if (_isStopped) {
            return;
        }
        _isStopped = YES;

        // do not lock AudioQueueStop, or may be run into deadlock
        AudioQueueStop(_audioQueueRef, true);
        AudioQueueDispose(_audioQueueRef, true);
    }];
}

- (void)close
{
    [self stop];
    
    [self synchronized:^{
        _audioQueueRef = nil;
        
        if (_weakHolder) {
            CFRelease((__bridge CFTypeRef)_weakHolder);
            _weakHolder = nil;
        }
    }];
}

- (void)setPlaybackRate:(float)playbackRate
{
    [self synchronized:^{
        if (!_audioQueueRef) {
            return;
        }
        if (fabsf(playbackRate - 1.0f) <= 0.000001) {
            UInt32 propValue = 1;
            AudioQueueSetProperty(_audioQueueRef, kAudioQueueProperty_TimePitchBypass, &propValue, sizeof(propValue));
            AudioQueueSetParameter(_audioQueueRef, kAudioQueueParam_PlayRate, 1.0f);
        } else {
            UInt32 propValue = 0;
            AudioQueueSetProperty(_audioQueueRef, kAudioQueueProperty_TimePitchBypass, &propValue, sizeof(propValue));
            AudioQueueSetParameter(_audioQueueRef, kAudioQueueParam_PlayRate, playbackRate);
        }
    }];
}

- (void)setPlaybackVolume:(float)playbackVolume
{
    [self synchronized:^{
        if (!_audioQueueRef) {
            return;
        }
        float aq_volume = playbackVolume;
        if (fabsf(aq_volume - 1.0f) <= 0.000001) {
            AudioQueueSetParameter(_audioQueueRef, kAudioQueueParam_Volume, 1.f);
        } else {
            AudioQueueSetParameter(_audioQueueRef, kAudioQueueParam_Volume, aq_volume);
        }
    }];
}

- (double)get_latency_seconds
{
    return ((double)(kIJKAudioQueueNumberBuffers)) * _spec.samples / _spec.freq;
}

- (void)synchronized:(NS_NOESCAPE void(^)(void))work
{
    [_lock lock];
    work();
    [_lock unlock];
}

static void FSSDLAudioQueueOuptutCallback(void * inUserData, AudioQueueRef inAQ, AudioQueueBufferRef inBuffer) {
    @autoreleasepool {
        if (inUserData == NULL || inAQ == NULL || inBuffer == NULL) {
            return;
        }

        FSSDLAudioQueueWeakHolder *weakHolder = (__bridge FSSDLAudioQueueWeakHolder *)inUserData;
        FSSDLAudioQueueController *aqController = weakHolder.controller;
        if (!aqController) {
            return;
        }
        // 心跳：callback 被系统驱动 = 音频通路存活（isOutputAlive 据此判断停摆）
        aqController->_lastRenderCallbackAt = CACurrentMediaTime();
        if (aqController->_isPaused || aqController->_isStopped) {
            memset(inBuffer->mAudioData, aqController.spec.silence, inBuffer->mAudioDataByteSize);
        } else {
            if (*aqController.spec.callback != NULL) {
                (*aqController.spec.callback)(aqController.spec.userdata, inBuffer->mAudioData, inBuffer->mAudioDataByteSize);
            }
        }
        
        AudioQueueEnqueueBuffer(inAQ, inBuffer, 0, NULL);
    }
}

@end
