// Copyright (c) Wojciech Figat. All rights reserved.

// Implementation based on:
// "Temporal Reprojection Anti-Aliasing in INSIDE", Lasse Jon Fuglsang Pedersen at GDC 2026
// Source: https://github.com/playdeadgames/temporal, MIT Licence, 2015 Playdead

// Configs
#define UNJITTER_INPUT 1
#define UNJITTER_NEIGHBORHOOD 0
#define UNJITTER_VELOCITY_DEPTH 0
#define MINMAX_3X3 1
#define DISOCCLUSION_REJECTION 1
#define FLICKER_REDUCTION 1
#define FOLIAGE_WIDE_CLIP (FLICKER_REDUCTION && MINMAX_3X3)
//#define MINMAX_3X3_ROUNDED 1
//#define MINMAX_4TAP_VARYING 1
#define DEBUG_LUMINANCE_DIFF 0
#define DEBUG_MOTION 0
#define DEBUG_VELOCITY_REJECTION 0
#define DEBUG_DISOCCLUSION 0
#define DEBUG_FLICKER 0
#define DEBUG_FOLIAGE 0

#define NO_GBUFFER_SAMPLING
#define NEED_DEPTH_VELOCITY (MINMAX_4TAP_VARYING)
#if NEED_DEPTH_VELOCITY
#define VelocityDepth float3
#else
#define VelocityDepth float2
#endif

#include "./Flax/Common.hlsl"
#include "./Flax/GBuffer.hlsl"
#include "./Flax/Math/Noise.hlsl"
#include "./Flax/AntiAliasing/Temporal.hlsl"

META_CB_BEGIN(0, Data)
float2 ScreenSizeInv;
float2 JitterInv;
float2 MotionScale;
float StationaryBlending;
float MotionBlending;
float3 QuantizationError;
float Sharpness;
GBufferData GBuffer;
META_CB_END

Texture2D Input : register(t0);
Texture2D InputHistory : register(t1);
Texture2D MotionVectors : register(t2);
Texture2D Depth : register(t3);
Texture2D FlickerHistory : register(t4);
Texture2D GBuffer1 : register(t5);

// Checks if there is foliage (or any other subsurface material) at the given pixel. Returns 1 if there is, otherwise 0.
float IsFoliage(float2 uv)
{
    int shadingModel = (int)(SAMPLE_RT(GBuffer1, uv).a * 3.999);
    return IsSubsurfaceMode(shadingModel) ? 1.0f : 0.0f;
}

// Samples nearby pixels and returns (uv, raw depth) of the closest one to camera.
float3 FindClosestDepth3x3(float2 uv)
{
    float2 du = float2(ScreenSizeInv.x, 0.0);
    float2 dv = float2(0.0, ScreenSizeInv.y);

    float3 dtl = float3(-1, -1, SAMPLE_RT_DEPTH(Depth, uv - dv - du));
    float3 dtc = float3( 0, -1, SAMPLE_RT_DEPTH(Depth, uv - dv));
    float3 dtr = float3( 1, -1, SAMPLE_RT_DEPTH(Depth, uv - dv + du));

    float3 dml = float3(-1, 0, SAMPLE_RT_DEPTH(Depth, uv - du));
    float3 dmc = float3( 0, 0, SAMPLE_RT_DEPTH(Depth, uv).x);
    float3 dmr = float3( 1, 0, SAMPLE_RT_DEPTH(Depth, uv + du));

    float3 dbl = float3(-1, 1, SAMPLE_RT_DEPTH(Depth, uv + dv - du));
    float3 dbc = float3( 0, 1, SAMPLE_RT_DEPTH(Depth, uv + dv));
    float3 dbr = float3( 1, 1, SAMPLE_RT_DEPTH(Depth, uv + dv + du));

    float3 dmin = dtl;
#if REVERSE_Z
    #define FIND_MIN(a, b) a < b
#else
    #define FIND_MIN(a, b) a > b
#endif
    if (FIND_MIN(dmin.z, dtc.z)) dmin = dtc;
    if (FIND_MIN(dmin.z, dtr.z)) dmin = dtr;

    if (FIND_MIN(dmin.z, dml.z)) dmin = dml;
    if (FIND_MIN(dmin.z, dmc.z)) dmin = dmc;
    if (FIND_MIN(dmin.z, dmr.z)) dmin = dmr;

    if (FIND_MIN(dmin.z, dbl.z)) dmin = dbl;
    if (FIND_MIN(dmin.z, dbc.z)) dmin = dbc;
    if (FIND_MIN(dmin.z, dbr.z)) dmin = dbr;
#undef FIND_MIN

    return float3(uv + ScreenSizeInv.xy * dmin.xy, dmin.z);
}

// Samples nearby pixels and returns (velocity, uv) of the pixel with largest velocity.
float4 FindLargestVelocity(float2 uv, int range)
{
    float4 result = float4(0, 0, uv.x, uv.y);
    float vLargest = 0.0f;
    for (int y = -range; y <= range; y++)
    {
        for (int x = -range; x <= range; x++)
        {
            float2 vUV = uv + ScreenSizeInv * float2(x, y);
            float2 v = SAMPLE_RT_LINEAR(MotionVectors, vUV).xy;
            float vSize = dot(v, v);
            if (vSize > vLargest)
            {
                result = float4(v, vUV);
                vLargest = vSize;
            }
        }
    }
    return result;
}

VelocityDepth SampleVelocityDepth(float2 uv)
{
#if UNJITTER_VELOCITY_DEPTH
    uv -= JitterInv.xy;
#endif
    VelocityDepth velocityDepth;

#if QUALITY >= 2

    // 3x3 search for the largest velocity
    float4 largestVelocity = FindLargestVelocity(uv, 3);
    velocityDepth.xy = largestVelocity.xy;
#if NEED_DEPTH_VELOCITY
    velocityDepth.z = SAMPLE_RT_DEPTH(Depth, largestVelocity.zw);
#endif

#elif QUALITY >= 1

    // 3x3 search of the closest depth
    float3 closestDepth = FindClosestDepth3x3(uv);
    velocityDepth.xy = SAMPLE_RT_LINEAR(MotionVectors, closestDepth.xy).xy;
#if NEED_DEPTH_VELOCITY
    velocityDepth.z = closestDepth.z;
#endif

#else // QUALITY == 0

    // Current sample
    velocityDepth.xy = SAMPLE_RT_LINEAR(MotionVectors, uv).xy;
#if NEED_DEPTH_VELOCITY
    velocityDepth.z = SAMPLE_RT_DEPTH(Depth, uv);
#endif

#endif

#if NEED_DEPTH_VELOCITY
    // Linearize depth
    velocityDepth.z = LinearizeZ(GBuffer, velocityDepth.z);
#endif

    return velocityDepth;
}

// Pixel Shader for Temporal Anti-Aliasing
META_PS(true, FEATURE_LEVEL_ES2)
META_PERMUTATION_1(QUALITY=0)
META_PERMUTATION_1(QUALITY=1)
META_PERMUTATION_1(QUALITY=2)
float4 PS(Quad_VS2PS input, out float2 flicker : SV_Target1) : SV_Target0
{
    // Sample velocity and depth
    VelocityDepth velocityDepth = SampleVelocityDepth(input.TexCoord);

    flicker = 0;

    // Sample image and history
#if UNJITTER_INPUT
    float4 current = SAMPLE_RT_LINEAR(Input, input.TexCoord - JitterInv.xy);
#else
    float4 current = SAMPLE_RT_LINEAR(Input, input.TexCoord);
#endif
    float4 history = SAMPLE_RT_LINEAR(InputHistory, input.TexCoord - velocityDepth.xy);

    // Calculate min-max of current pixel neighbourhood
#if UNJITTER_NEIGHBORHOOD
    float2 uv = input.TexCoord - JitterInv.xy;
#else
    float2 uv = input.TexCoord;
#endif
#if MINMAX_3X3 || MINMAX_3X3_ROUNDED
    float2 du = float2(ScreenSizeInv.x, 0.0);
    float2 dv = float2(0.0, ScreenSizeInv.y);

    float4 ctl = SAMPLE_RT_LINEAR(Input, uv - dv - du);
    float4 ctc = SAMPLE_RT_LINEAR(Input, uv - dv);
    float4 ctr = SAMPLE_RT_LINEAR(Input, uv - dv + du);
    float4 cml = SAMPLE_RT_LINEAR(Input, uv - du);
    float4 cmc = SAMPLE_RT_LINEAR(Input, uv);
    float4 cmr = SAMPLE_RT_LINEAR(Input, uv + du);
    float4 cbl = SAMPLE_RT_LINEAR(Input, uv + dv - du);
    float4 cbc = SAMPLE_RT_LINEAR(Input, uv + dv);
    float4 cbr = SAMPLE_RT_LINEAR(Input, uv + dv + du);

    float4 cMin = min(ctl, min(ctc, min(ctr, min(cml, min(cmc, min(cmr, min(cbl, min(cbc, cbr))))))));
    float4 cMax = max(ctl, max(ctc, max(ctr, max(cml, max(cmc, max(cmr, max(cbl, max(cbc, cbr))))))));
    float4 cAvg = (ctl + ctc + ctr + cml + cmc + cmr + cbl + cbc + cbr) / 9.0f;
    float4 corners = 4.0f * (ctl + cbr) - 2.0f * current;

#if MINMAX_3X3_ROUNDED
    float4 cMin5 = min(ctc, min(cml, min(cmc, min(cmr, cbc))));
    float4 cMax5 = max(ctc, max(cml, max(cmc, max(cmr, cbc))));
    float4 cAvg5 = (ctc + cml + cmc + cmr + cbc) / 5.0;
    cMin = 0.5 * (cMin + cMin5);
    cMax = 0.5 * (cMax + cMax5);
    cAvg = 0.5 * (cAvg + cAvg5);
#endif
#elif MINMAX_4TAP_VARYING
    const float SubpixelThreshold = 0.5;
    const float GatherBase = 0.5;
    const float GatherSubpixelMotion = 0.1666;

    float velocityMagnitude = length(velocityDepth.xy / ScreenSizeInv.xy) * velocityDepth.z;
    float subpixelMotion = saturate(SubpixelThreshold / (velocityMagnitude + TAA_EPSILON));
    float minMaxSupport = GatherBase + GatherSubpixelMotion * subpixelMotion;

    float2 ssOffset01 = minMaxSupport * float2(-ScreenSizeInv.x, ScreenSizeInv.y);
    float2 ssOffset11 = minMaxSupport * float2(ScreenSizeInv.x, ScreenSizeInv.y);
    float4 c00 = SAMPLE_RT_LINEAR(Input, uv - ssOffset11);
    float4 c10 = SAMPLE_RT_LINEAR(Input, uv - ssOffset01);
    float4 c01 = SAMPLE_RT_LINEAR(Input, uv + ssOffset01);
    float4 c11 = SAMPLE_RT_LINEAR(Input, uv + ssOffset11);
    float4 corners = 4.0f * (c00 + c11) - 2.0f * current;

    float4 cMin = min(c00, min(c10, min(c01, c11)));
    float4 cMax = max(c00, max(c10, max(c01, c11)));
    float4 cAvg = (c00 + c10 + c01 + c11) / 4.0f;
#endif

    // Apply sharpening
    current += (current - (corners * 0.166667)) * Sharpness;
    current = clamp(current, 0, HDR_CLAMP_MAX);

    // Clamp current sample to neighbourhood pixels nearby colors to reduce ghosting artifacts
    float4 historyClipped = ClipAAB(cMin.xyz, cMax.xyz, clamp(cAvg, cMin, cMax), history);
#if FLICKER_REDUCTION
    // Details thinner than a pixel in front of the sky (eg. leaves, twigs) are missed by some of the jittered frames, whose neighbourhood then doesn't contain them: clipping would drop them from the history and they would flicker with the jitter sequence.
    // Such pixels start being clipped again and again. Count the starts (x - flicker amount) and let pixels with two or more recent ones keep most of what clipping cuts off.
    // It's only for the edges against the sky, where the contrast is the highest and nothing else changes fast: effects in front of surfaces (eg. bullet hits, sparks) come and go as often and would leave trails.
    // The amounts are whole steps of the 8-bit target
    const float flickerStep = 77.0f / 255.0f; // Added by each start of clipping
    const float flickerDecay = 1.0f / 255.0f; // Taken off each frame, slow as details that move (eg. leaves in the wind) are clipped at irregular times
    const float flickerThreshold = 0.31f; // Over a single start, so one change in the scene (eg. flash, light) is clipped
    const float flickerMinCut = 0.1f; // Relative luminance change from which clipping counts
    const float flickerMaxPixels = 0.5f; // Motion (in pixels per frame) up to which flickering pixels keep what clipping cuts off, none from twice that as it would leave trails
    const float flickerMovingFrames = 7.0f; // Frames for which a pixel still counts as moving, so what moved away from it is clipped first
    const float flickerKeep = 0.9f; // Share of the clipped off part that flickering pixels keep
    const float flickerMaxRatio = 64.0f; // Luminance ratio between the history and the clipped one up to which flickering pixels keep it (bright clouds behind dark leaves), none from twice that
    const float flickerEdgeFrames = 12.0f; // Frames for which a pixel still counts as an edge against the sky, more than the 8 of the jitter sequence (see RenderView::Prepare) as some of them see only one side of it
    float2 flickerPrev = SAMPLE_RT(FlickerHistory, input.TexCoord - velocityDepth.xy).xy;

    // The second channel packs how many frames are left as moving (0-7, times 32), whether the last frame was clipped (16) and how many frames are left as an edge against the sky (0-15)
    float flickerPacked = floor(flickerPrev.y * 255.0f + 0.5f);
    float movingFrames = floor(flickerPacked / 32.0f);
    flickerPacked -= movingFrames * 32.0f;
    float wasClipped = step(16.0f, flickerPacked);
    float edgeFrames = max(flickerPacked - wasClipped * 16.0f - 1.0f, 0.0f);
    float depthMin = 1.0f, depthMax = 0.0f;
    for (int y = -1; y <= 1; y++)
    {
        for (int x = -1; x <= 1; x++)
        {
            float depth = SAMPLE_RT_DEPTH(Depth, input.TexCoord + ScreenSizeInv * float2(x, y));
            depthMin = min(depthMin, depth);
            depthMax = max(depthMax, depth);
        }
    }
#if REVERSE_Z
    bool isSkyEdge = depthMin <= 0.0f && depthMax > 0.0f;
#else
    bool isSkyEdge = depthMax >= 1.0f && depthMin < 1.0f;
#endif
    edgeFrames = isSkyEdge ? flickerEdgeFrames : edgeFrames;

    float historyLum = Luminance(history.rgb);
    float historyClippedLum = Luminance(historyClipped.rgb);
    float lumMax = max(max(historyLum, historyClippedLum), 0.0001f);
    float lumMin = max(min(historyLum, historyClippedLum), 0.0001f);
    float isClipped = lumMax - lumMin > flickerMinCut * lumMax ? 1.0f : 0.0f;
    float clipStarted = isClipped * (1.0f - wasClipped);
    float flickerStill = saturate(2.0f - length(velocityDepth.xy / ScreenSizeInv) / flickerMaxPixels);
    movingFrames = flickerStill > 0.0f ? max(movingFrames - 1.0f, 0.0f) : flickerMovingFrames;
    flickerStill *= step(movingFrames, 0.5f);
    flicker.x = saturate(flickerPrev.x + clipStarted * flickerStep - flickerDecay) * step(0.5f, edgeFrames);
    flicker.y = (movingFrames * 32.0f + isClipped * 16.0f + edgeFrames) / 255.0f;
#if DEBUG_FLICKER
    return flicker.xxxx;
#endif
    float flickerAmount = step(flickerThreshold, flickerPrev.x) * step(0.5f, edgeFrames) * saturate(2.0f - lumMax / (lumMin * flickerMaxRatio));
#if FOLIAGE_WIDE_CLIP
    // Foliage in front of other surfaces (eg. grass blades over the ground) flickers for the same reason. Clip its history to a wider neighbourhood, which contains the blades and the gaps that this frame missed right next to the pixel.
    // The history stays within the colors around the pixel in this frame, so effects in front of the foliage (eg. bullet hits, sparks) don't leave their own color behind.
    // Edges against the sky are left to the flicker amount above, as leaves are sparse there.
    float foliage = 0.0f;
    BRANCH
    if (flickerStill > 0.0f && edgeFrames < 0.5f)
    {
        const float2 wideOffsets[8] = { float2(-2, -2), float2(0, -2), float2(2, -2), float2(-2, 0), float2(2, 0), float2(-2, 2), float2(0, 2), float2(2, 2) };
        float4 wideMin = cMin, wideMax = cMax;
        foliage = IsFoliage(input.TexCoord);
        for (int i = 0; i < 8; i++)
        {
            float2 wideUV = uv + ScreenSizeInv * wideOffsets[i];
            float4 wideColor = SAMPLE_RT_LINEAR(Input, wideUV);
            wideMin = min(wideMin, wideColor);
            wideMax = max(wideMax, wideColor);
            foliage = max(foliage, IsFoliage(wideUV));
        }
        float4 historyWide = ClipAAB(wideMin.xyz, wideMax.xyz, clamp(cAvg, wideMin, wideMax), history);
        historyClipped = lerp(historyClipped, historyWide, foliage * flickerStill);
    }
#if DEBUG_FOLIAGE
    return foliage.xxxx;
#endif
#endif
    history = lerp(historyClipped, history, flickerKeep * flickerAmount * flickerStill);
#else
    history = historyClipped;
#endif
    //history = clamp(history, cMin, cMax);

    // Calculate history weight from unbiased luminance diff
    float historyBlend = TemporalHistoryWeight(current, history, MotionBlending);
#if DEBUG_LUMINANCE_DIFF
    return historyBlend.xxxx;
#endif

    // Higher history blend when there is no motion
    float motion = saturate(length(velocityDepth.xy) * 1000.0f);
#if DEBUG_MOTION
    return motion.xxxx;
#endif
    historyBlend = lerp(StationaryBlending, historyBlend, motion);

    // Lower history blend when motion goes outside the view
    const float velocityMin = 2.0f;
    const float velocityMax = 20.0f;
    const float velocityRange = velocityMax - velocityMin;
    float velocityRejection = clamp(length(velocityDepth.xy * MotionScale) - velocityMin, 0.0, velocityRange) / velocityRange;
#if DEBUG_VELOCITY_REJECTION
    return velocityRejection.xxxx;
#endif
    historyBlend = lerp(historyBlend, 0.0f, velocityRejection);

#if DISOCCLUSION_REJECTION
    // Reject history at disoccluded pixels: the motion at the history uv differs a lot from this pixel's own motion
    const float disocclusionRatio = 0.5f;
    const float disocclusionRatioScale = 3.0f;
    const float disocclusionMinPixels = 1.0f;
    float2 ownVelocity = SAMPLE_RT(MotionVectors, input.TexCoord).xy / ScreenSizeInv;
    float2 historyVelocity = SAMPLE_RT(MotionVectors, input.TexCoord - velocityDepth.xy).xy / ScreenSizeInv;
    float velocityDiff = length(ownVelocity - historyVelocity);
    float velocityLength = max(max(length(ownVelocity), length(historyVelocity)), 1.0f);
    // Relative term: the difference is a large share of the motion; absolute term: it's over a pixel
    float disocclusion = saturate((velocityDiff / velocityLength - disocclusionRatio) * disocclusionRatioScale);
    disocclusion *= saturate(velocityDiff - disocclusionMinPixels);
#if FLICKER_REDUCTION
    // Leaves that move in front of the still sky differ in motion from the gaps between them, which would reject the history of flickering pixels each time the jitter moves them from one to the other.
    // It's still clipped, so it can't leave long trails
    disocclusion *= 1.0f - flickerAmount;
#endif
#if DEBUG_DISOCCLUSION
    return disocclusion.xxxx;
#endif
    historyBlend = lerp(historyBlend, 0.0f, disocclusion);
#endif

    // Blend current frame with history
    float4 color = lerp(current, history, historyBlend);

    // Apply quantization error to reduce yellowish artifacts due to R11G11B10 format
    float noise = rand2dTo1d(input.TexCoord);
    color.rgb = QuantizeColor(color.rgb, noise, QuantizationError);

    return color;
}
