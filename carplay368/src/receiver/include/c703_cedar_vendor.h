/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_CEDAR_VENDOR_H
#define C703_CEDAR_VENDOR_H
/* Original vehicle libvdecoder.so DWARF, not the public H6 layout. */
#include <stdint.h>
#include <stddef.h>
/* Verified in this instrument's libvdecoder.so DWARF enumeration. */
enum { C703_CEDAR_NO_FRAME_BUFFER = 4 };
typedef struct {
    int eCodecFormat; /* offset 0 */
    int nWidth; /* offset 4 */
    int nHeight; /* offset 8 */
    int nFrameRate; /* offset 12 */
    int nFrameDuration; /* offset 16 */
    int nAspectRatio; /* offset 20 */
    int bIs3DStream; /* offset 24 */
    int nCodecSpecificDataLen; /* offset 28 */
    char* pCodecSpecificData; /* offset 32 */
    int bSecureStreamFlag; /* offset 40 */
    int bSecureStreamFlagLevel1; /* offset 44 */
    int bIsFramePackage; /* offset 48 */
    int h265ReferencePictureNum; /* offset 52 */
    int bReOpenEngine; /* offset 56 */
    int bIsFrameCtsTestFlag; /* offset 60 */
} VideoStreamInfo;
_Static_assert(sizeof(VideoStreamInfo) == 64, "vendor VideoStreamInfo ABI");
_Static_assert(offsetof(VideoStreamInfo, eCodecFormat) == 0, "vendor VideoStreamInfo.eCodecFormat");
_Static_assert(offsetof(VideoStreamInfo, nWidth) == 4, "vendor VideoStreamInfo.nWidth");
_Static_assert(offsetof(VideoStreamInfo, nHeight) == 8, "vendor VideoStreamInfo.nHeight");
_Static_assert(offsetof(VideoStreamInfo, nFrameRate) == 12, "vendor VideoStreamInfo.nFrameRate");
_Static_assert(offsetof(VideoStreamInfo, nFrameDuration) == 16, "vendor VideoStreamInfo.nFrameDuration");
_Static_assert(offsetof(VideoStreamInfo, nAspectRatio) == 20, "vendor VideoStreamInfo.nAspectRatio");
_Static_assert(offsetof(VideoStreamInfo, bIs3DStream) == 24, "vendor VideoStreamInfo.bIs3DStream");
_Static_assert(offsetof(VideoStreamInfo, nCodecSpecificDataLen) == 28, "vendor VideoStreamInfo.nCodecSpecificDataLen");
_Static_assert(offsetof(VideoStreamInfo, pCodecSpecificData) == 32, "vendor VideoStreamInfo.pCodecSpecificData");
_Static_assert(offsetof(VideoStreamInfo, bSecureStreamFlag) == 40, "vendor VideoStreamInfo.bSecureStreamFlag");
_Static_assert(offsetof(VideoStreamInfo, bSecureStreamFlagLevel1) == 44, "vendor VideoStreamInfo.bSecureStreamFlagLevel1");
_Static_assert(offsetof(VideoStreamInfo, bIsFramePackage) == 48, "vendor VideoStreamInfo.bIsFramePackage");
_Static_assert(offsetof(VideoStreamInfo, h265ReferencePictureNum) == 52, "vendor VideoStreamInfo.h265ReferencePictureNum");
_Static_assert(offsetof(VideoStreamInfo, bReOpenEngine) == 56, "vendor VideoStreamInfo.bReOpenEngine");
_Static_assert(offsetof(VideoStreamInfo, bIsFrameCtsTestFlag) == 60, "vendor VideoStreamInfo.bIsFrameCtsTestFlag");
typedef struct {
    int bScaleDownEn; /* offset 0 */
    int bRotationEn; /* offset 4 */
    int bSecOutputEn; /* offset 8 */
    int nHorizonScaleDownRatio; /* offset 12 */
    int nVerticalScaleDownRatio; /* offset 16 */
    int nSecHorizonScaleDownRatio; /* offset 20 */
    int nSecVerticalScaleDownRatio; /* offset 24 */
    int nRotateDegree; /* offset 28 */
    int bThumbnailMode; /* offset 32 */
    int eOutputPixelFormat; /* offset 36 */
    int eSecOutputPixelFormat; /* offset 40 */
    int bNoBFrames; /* offset 44 */
    int bDisable3D; /* offset 48 */
    int bSupportMaf; /* offset 52 */
    int bDispErrorFrame; /* offset 56 */
    int nVbvBufferSize; /* offset 60 */
    int nFrameBufferNum; /* offset 64 */
    int bSecureosEn; /* offset 68 */
    int bGpuBufValid; /* offset 72 */
    int nAlignStride; /* offset 76 */
    int bIsSoftDecoderFlag; /* offset 80 */
    int bVirMallocSbm; /* offset 84 */
    int bSupportPallocBufBeforeDecode; /* offset 88 */
    int nDeInterlaceHoldingFrameBufferNum; /* offset 92 */
    int nDisplayHoldingFrameBufferNum; /* offset 96 */
    int nRotateHoldingFrameBufferNum; /* offset 100 */
    int nDecodeSmoothFrameBufferNum; /* offset 104 */
    int bIsTvStream; /* offset 108 */
    int bIsFullFramePerPiece; /* offset 112 */
    void* memops; /* offset 120 */
    int eCtlAfbcMode; /* offset 128 */
    int eCtlIptvMode; /* offset 132 */
    void* veOpsS; /* offset 136 */
    void* pVeOpsSelf; /* offset 144 */
    int bConvertVp910bitTo8bit; /* offset 152 */
    unsigned int nVeFreq; /* offset 156 */
    int bCalledByOmxFlag; /* offset 160 */
    int bSetProcInfoEnable; /* offset 164 */
    int nSetProcInfoFreq; /* offset 168 */
    int nChannelNum; /* offset 172 */
    int nSupportMaxWidth; /* offset 176 */
    int nSupportMaxHeight; /* offset 180 */
    int commonConfigFlag; /* offset 184 */
} VConfig;
_Static_assert(sizeof(VConfig) == 192, "vendor VConfig ABI");
_Static_assert(offsetof(VConfig, bScaleDownEn) == 0, "vendor VConfig.bScaleDownEn");
_Static_assert(offsetof(VConfig, bRotationEn) == 4, "vendor VConfig.bRotationEn");
_Static_assert(offsetof(VConfig, bSecOutputEn) == 8, "vendor VConfig.bSecOutputEn");
_Static_assert(offsetof(VConfig, nHorizonScaleDownRatio) == 12, "vendor VConfig.nHorizonScaleDownRatio");
_Static_assert(offsetof(VConfig, nVerticalScaleDownRatio) == 16, "vendor VConfig.nVerticalScaleDownRatio");
_Static_assert(offsetof(VConfig, nSecHorizonScaleDownRatio) == 20, "vendor VConfig.nSecHorizonScaleDownRatio");
_Static_assert(offsetof(VConfig, nSecVerticalScaleDownRatio) == 24, "vendor VConfig.nSecVerticalScaleDownRatio");
_Static_assert(offsetof(VConfig, nRotateDegree) == 28, "vendor VConfig.nRotateDegree");
_Static_assert(offsetof(VConfig, bThumbnailMode) == 32, "vendor VConfig.bThumbnailMode");
_Static_assert(offsetof(VConfig, eOutputPixelFormat) == 36, "vendor VConfig.eOutputPixelFormat");
_Static_assert(offsetof(VConfig, eSecOutputPixelFormat) == 40, "vendor VConfig.eSecOutputPixelFormat");
_Static_assert(offsetof(VConfig, bNoBFrames) == 44, "vendor VConfig.bNoBFrames");
_Static_assert(offsetof(VConfig, bDisable3D) == 48, "vendor VConfig.bDisable3D");
_Static_assert(offsetof(VConfig, bSupportMaf) == 52, "vendor VConfig.bSupportMaf");
_Static_assert(offsetof(VConfig, bDispErrorFrame) == 56, "vendor VConfig.bDispErrorFrame");
_Static_assert(offsetof(VConfig, nVbvBufferSize) == 60, "vendor VConfig.nVbvBufferSize");
_Static_assert(offsetof(VConfig, nFrameBufferNum) == 64, "vendor VConfig.nFrameBufferNum");
_Static_assert(offsetof(VConfig, bSecureosEn) == 68, "vendor VConfig.bSecureosEn");
_Static_assert(offsetof(VConfig, bGpuBufValid) == 72, "vendor VConfig.bGpuBufValid");
_Static_assert(offsetof(VConfig, nAlignStride) == 76, "vendor VConfig.nAlignStride");
_Static_assert(offsetof(VConfig, bIsSoftDecoderFlag) == 80, "vendor VConfig.bIsSoftDecoderFlag");
_Static_assert(offsetof(VConfig, bVirMallocSbm) == 84, "vendor VConfig.bVirMallocSbm");
_Static_assert(offsetof(VConfig, bSupportPallocBufBeforeDecode) == 88, "vendor VConfig.bSupportPallocBufBeforeDecode");
_Static_assert(offsetof(VConfig, nDeInterlaceHoldingFrameBufferNum) == 92, "vendor VConfig.nDeInterlaceHoldingFrameBufferNum");
_Static_assert(offsetof(VConfig, nDisplayHoldingFrameBufferNum) == 96, "vendor VConfig.nDisplayHoldingFrameBufferNum");
_Static_assert(offsetof(VConfig, nRotateHoldingFrameBufferNum) == 100, "vendor VConfig.nRotateHoldingFrameBufferNum");
_Static_assert(offsetof(VConfig, nDecodeSmoothFrameBufferNum) == 104, "vendor VConfig.nDecodeSmoothFrameBufferNum");
_Static_assert(offsetof(VConfig, bIsTvStream) == 108, "vendor VConfig.bIsTvStream");
_Static_assert(offsetof(VConfig, bIsFullFramePerPiece) == 112, "vendor VConfig.bIsFullFramePerPiece");
_Static_assert(offsetof(VConfig, memops) == 120, "vendor VConfig.memops");
_Static_assert(offsetof(VConfig, eCtlAfbcMode) == 128, "vendor VConfig.eCtlAfbcMode");
_Static_assert(offsetof(VConfig, eCtlIptvMode) == 132, "vendor VConfig.eCtlIptvMode");
_Static_assert(offsetof(VConfig, veOpsS) == 136, "vendor VConfig.veOpsS");
_Static_assert(offsetof(VConfig, pVeOpsSelf) == 144, "vendor VConfig.pVeOpsSelf");
_Static_assert(offsetof(VConfig, bConvertVp910bitTo8bit) == 152, "vendor VConfig.bConvertVp910bitTo8bit");
_Static_assert(offsetof(VConfig, nVeFreq) == 156, "vendor VConfig.nVeFreq");
_Static_assert(offsetof(VConfig, bCalledByOmxFlag) == 160, "vendor VConfig.bCalledByOmxFlag");
_Static_assert(offsetof(VConfig, bSetProcInfoEnable) == 164, "vendor VConfig.bSetProcInfoEnable");
_Static_assert(offsetof(VConfig, nSetProcInfoFreq) == 168, "vendor VConfig.nSetProcInfoFreq");
_Static_assert(offsetof(VConfig, nChannelNum) == 172, "vendor VConfig.nChannelNum");
_Static_assert(offsetof(VConfig, nSupportMaxWidth) == 176, "vendor VConfig.nSupportMaxWidth");
_Static_assert(offsetof(VConfig, nSupportMaxHeight) == 180, "vendor VConfig.nSupportMaxHeight");
_Static_assert(offsetof(VConfig, commonConfigFlag) == 184, "vendor VConfig.commonConfigFlag");
typedef struct {
    char* pData; /* offset 0 */
    int nLength; /* offset 8 */
    int64_t nPts; /* offset 16 */
    int64_t nPcr; /* offset 24 */
    int bIsFirstPart; /* offset 32 */
    int bIsLastPart; /* offset 36 */
    int nID; /* offset 40 */
    int nStreamIndex; /* offset 44 */
    int bValid; /* offset 48 */
    unsigned int bVideoInfoFlag; /* offset 52 */
    void* pVideoInfo; /* offset 56 */
} VideoStreamDataInfo;
_Static_assert(sizeof(VideoStreamDataInfo) == 64, "vendor VideoStreamDataInfo ABI");
_Static_assert(offsetof(VideoStreamDataInfo, pData) == 0, "vendor VideoStreamDataInfo.pData");
_Static_assert(offsetof(VideoStreamDataInfo, nLength) == 8, "vendor VideoStreamDataInfo.nLength");
_Static_assert(offsetof(VideoStreamDataInfo, nPts) == 16, "vendor VideoStreamDataInfo.nPts");
_Static_assert(offsetof(VideoStreamDataInfo, nPcr) == 24, "vendor VideoStreamDataInfo.nPcr");
_Static_assert(offsetof(VideoStreamDataInfo, bIsFirstPart) == 32, "vendor VideoStreamDataInfo.bIsFirstPart");
_Static_assert(offsetof(VideoStreamDataInfo, bIsLastPart) == 36, "vendor VideoStreamDataInfo.bIsLastPart");
_Static_assert(offsetof(VideoStreamDataInfo, nID) == 40, "vendor VideoStreamDataInfo.nID");
_Static_assert(offsetof(VideoStreamDataInfo, nStreamIndex) == 44, "vendor VideoStreamDataInfo.nStreamIndex");
_Static_assert(offsetof(VideoStreamDataInfo, bValid) == 48, "vendor VideoStreamDataInfo.bValid");
_Static_assert(offsetof(VideoStreamDataInfo, bVideoInfoFlag) == 52, "vendor VideoStreamDataInfo.bVideoInfoFlag");
_Static_assert(offsetof(VideoStreamDataInfo, pVideoInfo) == 56, "vendor VideoStreamDataInfo.pVideoInfo");
typedef struct {
    int nID; /* offset 0 */
    int nStreamIndex; /* offset 4 */
    int ePixelFormat; /* offset 8 */
    int nWidth; /* offset 12 */
    int nHeight; /* offset 16 */
    int nLineStride; /* offset 20 */
    int nTopOffset; /* offset 24 */
    int nLeftOffset; /* offset 28 */
    int nBottomOffset; /* offset 32 */
    int nRightOffset; /* offset 36 */
    int nFrameRate; /* offset 40 */
    int nAspectRatio; /* offset 44 */
    int bIsProgressive; /* offset 48 */
    int bTopFieldFirst; /* offset 52 */
    int bRepeatTopField; /* offset 56 */
    int64_t nPts; /* offset 64 */
    int64_t nPcr; /* offset 72 */
    char* pData0; /* offset 80 */
    char* pData1; /* offset 88 */
    char* pData2; /* offset 96 */
    char* pData3; /* offset 104 */
    int bMafValid; /* offset 112 */
    char* pMafData; /* offset 120 */
    int nMafFlagStride; /* offset 128 */
    int bPreFrmValid; /* offset 132 */
    int nBufId; /* offset 136 */
    uintptr_t phyYBufAddr; /* offset 144 */
    uintptr_t phyCBufAddr; /* offset 152 */
    void* pPrivate; /* offset 160 */
    int nBufFd; /* offset 168 */
    int nBufStatus; /* offset 172 */
    int bTopFieldError; /* offset 176 */
    int bBottomFieldError; /* offset 180 */
    int nColorPrimary; /* offset 184 */
    int bFrameErrorFlag; /* offset 188 */
    void* pMetaData; /* offset 192 */
    int video_full_range_flag; /* offset 200 */
    int transfer_characteristics; /* offset 204 */
    int matrix_coeffs; /* offset 208 */
    uint8_t colour_primaries; /* offset 212 */
    int nLower2BitBufSize; /* offset 216 */
    int nLower2BitBufOffset; /* offset 220 */
    int nLower2BitBufStride; /* offset 224 */
    int b10BitPicFlag; /* offset 228 */
    int bEnableAfbcFlag; /* offset 232 */
    int nBufSize; /* offset 236 */
    int nAfbcSize; /* offset 240 */
    int nDebugCount; /* offset 244 */
    uint8_t nCurFrameInfo[72]; /* offset 248 */
} VideoPicture;
_Static_assert(sizeof(VideoPicture) == 320, "vendor VideoPicture ABI");
_Static_assert(offsetof(VideoPicture, nID) == 0, "vendor VideoPicture.nID");
_Static_assert(offsetof(VideoPicture, nStreamIndex) == 4, "vendor VideoPicture.nStreamIndex");
_Static_assert(offsetof(VideoPicture, ePixelFormat) == 8, "vendor VideoPicture.ePixelFormat");
_Static_assert(offsetof(VideoPicture, nWidth) == 12, "vendor VideoPicture.nWidth");
_Static_assert(offsetof(VideoPicture, nHeight) == 16, "vendor VideoPicture.nHeight");
_Static_assert(offsetof(VideoPicture, nLineStride) == 20, "vendor VideoPicture.nLineStride");
_Static_assert(offsetof(VideoPicture, nTopOffset) == 24, "vendor VideoPicture.nTopOffset");
_Static_assert(offsetof(VideoPicture, nLeftOffset) == 28, "vendor VideoPicture.nLeftOffset");
_Static_assert(offsetof(VideoPicture, nBottomOffset) == 32, "vendor VideoPicture.nBottomOffset");
_Static_assert(offsetof(VideoPicture, nRightOffset) == 36, "vendor VideoPicture.nRightOffset");
_Static_assert(offsetof(VideoPicture, nFrameRate) == 40, "vendor VideoPicture.nFrameRate");
_Static_assert(offsetof(VideoPicture, nAspectRatio) == 44, "vendor VideoPicture.nAspectRatio");
_Static_assert(offsetof(VideoPicture, bIsProgressive) == 48, "vendor VideoPicture.bIsProgressive");
_Static_assert(offsetof(VideoPicture, bTopFieldFirst) == 52, "vendor VideoPicture.bTopFieldFirst");
_Static_assert(offsetof(VideoPicture, bRepeatTopField) == 56, "vendor VideoPicture.bRepeatTopField");
_Static_assert(offsetof(VideoPicture, nPts) == 64, "vendor VideoPicture.nPts");
_Static_assert(offsetof(VideoPicture, nPcr) == 72, "vendor VideoPicture.nPcr");
_Static_assert(offsetof(VideoPicture, pData0) == 80, "vendor VideoPicture.pData0");
_Static_assert(offsetof(VideoPicture, pData1) == 88, "vendor VideoPicture.pData1");
_Static_assert(offsetof(VideoPicture, pData2) == 96, "vendor VideoPicture.pData2");
_Static_assert(offsetof(VideoPicture, pData3) == 104, "vendor VideoPicture.pData3");
_Static_assert(offsetof(VideoPicture, bMafValid) == 112, "vendor VideoPicture.bMafValid");
_Static_assert(offsetof(VideoPicture, pMafData) == 120, "vendor VideoPicture.pMafData");
_Static_assert(offsetof(VideoPicture, nMafFlagStride) == 128, "vendor VideoPicture.nMafFlagStride");
_Static_assert(offsetof(VideoPicture, bPreFrmValid) == 132, "vendor VideoPicture.bPreFrmValid");
_Static_assert(offsetof(VideoPicture, nBufId) == 136, "vendor VideoPicture.nBufId");
_Static_assert(offsetof(VideoPicture, phyYBufAddr) == 144, "vendor VideoPicture.phyYBufAddr");
_Static_assert(offsetof(VideoPicture, phyCBufAddr) == 152, "vendor VideoPicture.phyCBufAddr");
_Static_assert(offsetof(VideoPicture, pPrivate) == 160, "vendor VideoPicture.pPrivate");
_Static_assert(offsetof(VideoPicture, nBufFd) == 168, "vendor VideoPicture.nBufFd");
_Static_assert(offsetof(VideoPicture, nBufStatus) == 172, "vendor VideoPicture.nBufStatus");
_Static_assert(offsetof(VideoPicture, bTopFieldError) == 176, "vendor VideoPicture.bTopFieldError");
_Static_assert(offsetof(VideoPicture, bBottomFieldError) == 180, "vendor VideoPicture.bBottomFieldError");
_Static_assert(offsetof(VideoPicture, nColorPrimary) == 184, "vendor VideoPicture.nColorPrimary");
_Static_assert(offsetof(VideoPicture, bFrameErrorFlag) == 188, "vendor VideoPicture.bFrameErrorFlag");
_Static_assert(offsetof(VideoPicture, pMetaData) == 192, "vendor VideoPicture.pMetaData");
_Static_assert(offsetof(VideoPicture, video_full_range_flag) == 200, "vendor VideoPicture.video_full_range_flag");
_Static_assert(offsetof(VideoPicture, transfer_characteristics) == 204, "vendor VideoPicture.transfer_characteristics");
_Static_assert(offsetof(VideoPicture, matrix_coeffs) == 208, "vendor VideoPicture.matrix_coeffs");
_Static_assert(offsetof(VideoPicture, colour_primaries) == 212, "vendor VideoPicture.colour_primaries");
_Static_assert(offsetof(VideoPicture, nLower2BitBufSize) == 216, "vendor VideoPicture.nLower2BitBufSize");
_Static_assert(offsetof(VideoPicture, nLower2BitBufOffset) == 220, "vendor VideoPicture.nLower2BitBufOffset");
_Static_assert(offsetof(VideoPicture, nLower2BitBufStride) == 224, "vendor VideoPicture.nLower2BitBufStride");
_Static_assert(offsetof(VideoPicture, b10BitPicFlag) == 228, "vendor VideoPicture.b10BitPicFlag");
_Static_assert(offsetof(VideoPicture, bEnableAfbcFlag) == 232, "vendor VideoPicture.bEnableAfbcFlag");
_Static_assert(offsetof(VideoPicture, nBufSize) == 236, "vendor VideoPicture.nBufSize");
_Static_assert(offsetof(VideoPicture, nAfbcSize) == 240, "vendor VideoPicture.nAfbcSize");
_Static_assert(offsetof(VideoPicture, nDebugCount) == 244, "vendor VideoPicture.nDebugCount");
_Static_assert(offsetof(VideoPicture, nCurFrameInfo) == 248, "vendor VideoPicture.nCurFrameInfo");

/* ScMemOpsS prefix recovered from the same libvdecoder DWARF. */
struct c703_cedar_memops {
    int (*open)(void);
    void (*close)(void);
    int (*total_size)(void);
    void *(*palloc)(int, void *, void *);
    void (*pfree)(void *, void *, void *);
    void (*flush_cache)(void *, int);
};
_Static_assert(offsetof(struct c703_cedar_memops, flush_cache) == 40, "vendor cache ABI");
#endif
