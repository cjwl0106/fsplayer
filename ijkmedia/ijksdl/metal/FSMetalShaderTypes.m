//
//  FSMetalPixelTypes.h
//  FFmpegTutorial-macOS
//
//  Created by debugly on 2022/11/23.
//  Copyright © 2022 debugly's Awesome FFmpeg Tutorial. All rights reserved.
//

#import "FSMetalShaderTypes.h"
#import <CoreVideo/CVPixelBuffer.h>
#import <Metal/MTLPixelFormat.h>

static mp_format mp_formats[] = {
    {
        .cvpixfmt = kCVPixelFormatType_32BGRA,
        .planes = 1,
        .formats = {MTLPixelFormatBGRA8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_32ARGB,
        .planes = 1,
        .formats = {MTLPixelFormatBGRA8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_4444AYpCbCr16,
        .planes = 1,
        .formats = {MTLPixelFormatRGBA16Unorm}
    },
#if TARGET_OS_OSX
    {
        .cvpixfmt = kCVPixelFormatType_422YpCbCr8,
        .planes = 1,
        .formats = {MTLPixelFormatBGRG422}
    },
    {
        .cvpixfmt = kCVPixelFormatType_422YpCbCr8_yuvs,
        .planes = 1,
        .formats = {MTLPixelFormatGBGR422}
    },
    {
        .cvpixfmt = kCVPixelFormatType_422YpCbCr8FullRange,
        .planes = 1,
        .formats = {MTLPixelFormatGBGR422}
    },
#endif
    {
        .cvpixfmt = kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange,
        .planes = 2,
        .formats = {MTLPixelFormatR8Unorm,MTLPixelFormatRG8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_444YpCbCr8BiPlanarFullRange,
        .planes = 2,
        .formats = {MTLPixelFormatR8Unorm,MTLPixelFormatRG8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
        .planes = 2,
        .formats = {MTLPixelFormatR8Unorm,MTLPixelFormatRG8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
        .planes = 2,
        .formats = {MTLPixelFormatR8Unorm,MTLPixelFormatRG8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        .planes = 2,
        .formats = {MTLPixelFormatR8Unorm,MTLPixelFormatRG8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        .planes = 2,
        .formats = {MTLPixelFormatR8Unorm,MTLPixelFormatRG8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
        .planes = 2,
        .formats = {MTLPixelFormatR16Unorm,MTLPixelFormatRG16Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
        .planes = 2,
        .formats = {MTLPixelFormatR16Unorm,MTLPixelFormatRG16Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
        .planes = 2,
        .formats = {MTLPixelFormatR16Unorm,MTLPixelFormatRG16Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
        .planes = 2,
        .formats = {MTLPixelFormatR16Unorm,MTLPixelFormatRG16Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        .planes = 2,
        .formats = {MTLPixelFormatR16Unorm,MTLPixelFormatRG16Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        .planes = 2,
        .formats = {MTLPixelFormatR16Unorm,MTLPixelFormatRG16Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_444YpCbCr16BiPlanarVideoRange,
        .planes = 2,
        .formats = {MTLPixelFormatR16Unorm,MTLPixelFormatRG16Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_422YpCbCr16BiPlanarVideoRange,
        .planes = 2,
        .formats = {MTLPixelFormatR16Unorm,MTLPixelFormatRG16Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_420YpCbCr8Planar,
        .planes = 3,
        .formats = {MTLPixelFormatR8Unorm,MTLPixelFormatR8Unorm,MTLPixelFormatR8Unorm}
    },
    {
        .cvpixfmt = kCVPixelFormatType_420YpCbCr8PlanarFullRange,
        .planes = 3,
        .formats = {MTLPixelFormatR8Unorm,MTLPixelFormatR8Unorm,MTLPixelFormatR8Unorm}
    }
};

#define MP_ARRAY_SIZE(s) (sizeof(s) / sizeof((s)[0]))

mp_format * mp_get_metal_format(uint32_t cvpixfmt)
{
    for (int i = 0; i < MP_ARRAY_SIZE(mp_formats); i++) {
        if (mp_formats[i].cvpixfmt == cvpixfmt)
            return &mp_formats[i];
    }
    return NULL;
}

//https://developer.apple.com/library/archive/samplecode/AVBasicVideoOutput/Listings/AVBasicVideoOutput_APLEAGLView_m.html
//
// YUV→RGB 转换矩阵。limited(video) range 与 full range 使用各自正确的系数：
// - limited range：Y ∈ [16,235]，需 1.164 增益扩到 [0,1]
// - full range：Y ∈ [0,255] 已是归一化线性值，Y 通道系数应为 1.0
//   （旧实现 full range 仍用 1.164 系数只清零 offset，画面整体过亮 16.4%，
//    Y=255 处还会 >1 削顶；与美颜 SDK 等按标准 full-range 转换的链路对比时
//    表现为"开美颜面板画面变暗"——实际是直渲路径过亮、SDK 输出才是正确亮度）
FSConvertMatrix ijk_metal_create_color_matrix(FSYUV2RGBColorMatrixType matrixType, int fullRange)
{
    FSConvertMatrix matrix = {0.0};
    switch (matrixType) {
        case FSYUV2RGBColorMatrixBT601:
        {
            if (fullRange) {
                // BT.601 full range 标准系数。
                // matrix_float3x3 按列初始化，M*v 展开后：
                // R = col0.x*Y + col1.x*U + col2.x*V，即 col0=Y系数列、col1=U系数列、col2=V系数列
                // R = Y + 1.402V, G = Y - 0.344U - 0.714V, B = Y + 1.772U
                matrix.colorMatrix = (matrix_float3x3){
                    (simd_float3){1.0,    1.0,   1.0  },
                    (simd_float3){0.0,  -0.344, 1.772},
                    (simd_float3){1.402, -0.714, 0.0 },
                };
            } else {
                matrix.colorMatrix = (matrix_float3x3){
                    (simd_float3){1.164,  1.164, 1.164},
                    (simd_float3){0.0,   -0.392, 2.017},
                    (simd_float3){1.596, -0.813, 0.0},
                };
            }
        }
            break;
        case FSYUV2RGBColorMatrixBT709:
        {
            if (fullRange) {
                // BT.709 full range 标准系数（列布局同上）
                // R = Y + 1.5748V, G = Y - 0.1873U - 0.4681V, B = Y + 1.8556U
                matrix.colorMatrix = (matrix_float3x3){
                    (simd_float3){1.0,     1.0,     1.0   },
                    (simd_float3){0.0,   -0.1873,  1.8556},
                    (simd_float3){1.5748, -0.4681, 0.0   },
                };
            } else {
                matrix.colorMatrix = (matrix_float3x3){
                    (simd_float3){1.164,  1.164, 1.164},
                    (simd_float3){0.0,   -0.213, 2.112},
                    (simd_float3){1.793, -0.533, 0.0},
                };
            }
        }
            break;
        case FSYUV2RGBColorMatrixBT2020:
        {
            if (fullRange) {
                // BT.2020 full range 标准系数（列布局同上）
                // R = Y + 1.4746V, G = Y - 0.1646U - 0.5714V, B = Y + 1.8814U
                matrix.colorMatrix = (matrix_float3x3){
                    (simd_float3){1.0,     1.0,     1.0   },
                    (simd_float3){0.0,   -0.1646,  1.8814},
                    (simd_float3){1.4746, -0.5714, 0.0   },
                };
            } else {
                matrix.colorMatrix = (matrix_float3x3){
                    (simd_float3){1.164384, 1.164384 , 1.164384},
                    (simd_float3){0.0     , -0.187326, 2.14177},
                    (simd_float3){1.67867 , -0.65042 , 0.0},
                };
            }
        }
            break;
        case FSYUV2RGBColorMatrixNone:
        {
            break;
        }
    }

    vector_float3 offset;
    if (fullRange) {
        offset = (vector_float3){ 0.0, -0.5, -0.5};
    } else {
        offset = (vector_float3){ -(16.0/255.0), -0.5, -0.5};
    }
    matrix.offset = offset;
    return matrix;
}
