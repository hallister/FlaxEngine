// Copyright (c) Wojciech Figat. All rights reserved.

#define USE_GBUFFER_CUSTOM_DATA
#define SHADOWS_CSM_DITHERING 1

#include "./Flax/Common.hlsl"
#include "./Flax/GBuffer.hlsl"
#include "./Flax/MaterialCommon.hlsl"
#include "./Flax/Shadows/ShadowsSampling.hlsl"

META_CB_BEGIN(0, PerLight)
GBufferData GBuffer;
LightData Light;
float4x4 WVP;
float4x4 ViewProjectionMatrix;
uint FrameIndexMod8;
float TemporalTime;
float ContactShadowsDistance;
float ContactShadowsLength;
float3 Dummy0;
float ContactShadowsMaxLength;
META_CB_END

Buffer<float4> ShadowsBuffer : register(t5);
Texture2D<float> ShadowMap : register(t6);

DECLARE_GBUFFERDATA_ACCESS(GBuffer)

#if CONTACT_SHADOWS

#include "./Flax/Math/Noise.hlsl"

// How much a surface takes part in contact shadows, both as the one shadowed and as the one casting. Subsurface and foliage surfaces fade them out over the upper half of the material opacity.
float GetContactShadowStrength(int shadingModel, float opacity)
{
    return IsSubsurfaceMode(shadingModel) ? saturate(opacity * 2.0f - 1.0f) : 1.0f;
}

float RayCastScreenSpaceShadow(GBufferData gBufferData, GBufferSample gBuffer, float3 rayStartWS, float3 rayDirWS, float rayLength, float maxRayLength, float dither = 0.5f)
{
    uint2 depthSize;
    Depth.GetDimensions(depthSize.x, depthSize.y);
#if SHADOWS_QUALITY == 3
    const uint maxSteps = 16;
#elif SHADOWS_QUALITY == 2
    const uint maxSteps = 12;
#else
    const uint maxSteps = 8;
#endif

    // Build start and end points of the trace
    float distanceFade = 1 - saturate(pow(length(gBuffer.WorldPos - gBufferData.ViewPos) / ContactShadowsDistance, 2));
    float pixelWorldSize = 2.0f * gBufferData.InvProjectionMatrix[1][1] * gBuffer.ViewPos.z / (float)depthSize.y;
    float viewRayLength = gBufferData.InvProjectionMatrix[1][1] * gBuffer.ViewPos.z * rayLength;
    float maxShadowLength = viewRayLength * distanceFade;
    BRANCH
    if (maxRayLength > 0.0f && viewRayLength > maxRayLength)
    {
        // Limit the ray in world units. Scale the relative length as it drives the surface thickness too, otherwise things meters above a distant surface would still shadow it
        rayLength *= maxRayLength / viewRayLength;
        maxShadowLength = maxRayLength * distanceFade;

        // Fade out as the ray gets down to a few pixels on the screen (or from the start of the limit, if it's that short there already)
        distanceFade *= saturate(2.0f * maxRayLength / min(pixelWorldSize * 4.0f, viewRayLength) - 1.0f);
        if (distanceFade <= 0.0f)
            return 1.0f;
    }

    // Start the trace a little off the surface, along its normal, by about the size of a pixel there, so the ray doesn't hit the surface it starts on (on surfaces the light skims, the depth buffer's precision and the per-frame dither made it hit and miss from frame to frame)
    rayStartWS += gBuffer.Normal * (pixelWorldSize * 1.5f);
    float4 rayStartCS = PROJECT_POINT(float4(rayStartWS, 1), ViewProjectionMatrix);
    float4 rayDirCS = PROJECT_POINT(float4(rayDirWS * maxShadowLength, 0), ViewProjectionMatrix);
    float4 rayEndCS = rayStartCS + rayDirCS;
    float3 rayStart = rayStartCS.xyz / rayStartCS.w;
    float3 rayEnd = rayEndCS.xyz / rayEndCS.w;

    // Use initial ray step that isn't sub-pixel to avoid in low-resolution
    float3 raySize = rayEnd - rayStart;
    float2 rayStepDst = abs(raySize).xy * depthSize;
    float rayStepDstMax = max(rayStepDst.x, rayStepDst.y); // Longer axis, so rays running along one screen axis don't start past their end
    float3 rayStepMin = raySize / max(min((float)maxSteps, rayStepDstMax), 1);
    float3 rayStep = raySize / maxSteps;
    float3 ray = rayStart + rayStepMin * (dither * 2 + 1.0f);

    // Sample over the ray
    float lightAmountMax = 0;
    for (uint step = 0; step < maxSteps; step++)
    {
        float2 rayUV = ProjectClipToUV(ray.xy);
        float sceneDepth = SampleDepth(gBufferData, rayUV) * gBufferData.ViewFar;
        float rayDepth = LinearizeZ(gBufferData, ray.z) * gBufferData.ViewFar * 0.998;
        float surfaceThickness = 0.035f + rayDepth * rayLength;
        float depthTestHardness = max(0.005f, pixelWorldSize); // Soften the depth test with distance, as the depth buffer gets less precise there
        float lightAmount = saturate((rayDepth - sceneDepth) / depthTestHardness) * saturate((sceneDepth + surfaceThickness - rayDepth) / depthTestHardness);
        BRANCH
        if (lightAmount > lightAmountMax)
        {
            // Fade out the shadows cast by thin surfaces (eg. grass blades and leaves)
            int casterShadingModel = (int)(SAMPLE_RT(GBuffer1, rayUV).a * 3.999);
            lightAmount *= GetContactShadowStrength(casterShadingModel, SampleGBufferCustomData(rayUV).a);
            lightAmountMax = max(lightAmountMax, lightAmount);
        }
        ray += rayStep;
    }

    return 1 - lightAmountMax * distanceFade;
}

// Calculates how much of the light gets past the screen-space contact shadows. On subsurface materials (eg. foliage) they fade out over the upper half of the opacity as the light goes through thin surfaces, so masses of them (eg. grass) can be drawn without hard contact shadows. The lower half is left out, as opacity controls the shadow on the light passing through the surface too (see CalculateSubsurfaceOcclusion)
float GetContactShadow(GBufferData gBufferData, GBufferSample gBuffer, float3 lightDirection, float dither)
{
    float strength = GetContactShadowStrength(gBuffer.ShadingModel, gBuffer.CustomData.a);
    BRANCH
    if (strength < 0.01f) // Half opacity is slightly above 0.5 in 8-bit GBuffer
        return 1.0f;
    float contactShadow = RayCastScreenSpaceShadow(gBufferData, gBuffer, gBuffer.WorldPos, lightDirection, ContactShadowsLength, ContactShadowsMaxLength, dither);
    return lerp(1.0f, contactShadow, strength);
}

#endif

// Vertex Shader for shadow volume model rendering
META_VS(true, FEATURE_LEVEL_ES2)
META_VS_IN_ELEMENT(POSITION, 0, R32G32B32_FLOAT, 0, 0, PER_VERTEX, 0, true)
Model_VS2PS VS_Model(ModelInput_PosOnly input)
{
	Model_VS2PS output;
	output.Position = PROJECT_POINT(float4(input.Position.xyz, 1), WVP);
	output.ScreenPos = output.Position;
	return output;
}

// Pixel shader for directional light shadow rendering
META_PS(true, FEATURE_LEVEL_ES2)
META_PERMUTATION_3(SHADOWS_QUALITY=0,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=0)
META_PERMUTATION_3(SHADOWS_QUALITY=1,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=0)
META_PERMUTATION_3(SHADOWS_QUALITY=2,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=0)
META_PERMUTATION_3(SHADOWS_QUALITY=3,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=0)
META_PERMUTATION_3(SHADOWS_QUALITY=0,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=0)
META_PERMUTATION_3(SHADOWS_QUALITY=1,CONTACT_SHADOWS=1,SHADOWS_CSM_BLENDING=0)
META_PERMUTATION_3(SHADOWS_QUALITY=2,CONTACT_SHADOWS=1,SHADOWS_CSM_BLENDING=0)
META_PERMUTATION_3(SHADOWS_QUALITY=3,CONTACT_SHADOWS=1,SHADOWS_CSM_BLENDING=0)
META_PERMUTATION_3(SHADOWS_QUALITY=0,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=1)
META_PERMUTATION_3(SHADOWS_QUALITY=1,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=1)
META_PERMUTATION_3(SHADOWS_QUALITY=2,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=1)
META_PERMUTATION_3(SHADOWS_QUALITY=3,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=1)
META_PERMUTATION_3(SHADOWS_QUALITY=0,CONTACT_SHADOWS=0,SHADOWS_CSM_BLENDING=1)
META_PERMUTATION_3(SHADOWS_QUALITY=1,CONTACT_SHADOWS=1,SHADOWS_CSM_BLENDING=1)
META_PERMUTATION_3(SHADOWS_QUALITY=2,CONTACT_SHADOWS=1,SHADOWS_CSM_BLENDING=1)
META_PERMUTATION_3(SHADOWS_QUALITY=3,CONTACT_SHADOWS=1,SHADOWS_CSM_BLENDING=1)
float4 PS_DirLight(Quad_VS2PS input) : SV_Target0
{
	// Sample GBuffer
	GBufferData gBufferData = GetGBufferData();
	GBufferSample gBuffer = SampleGBuffer(gBufferData, input.TexCoord);

	// Sample shadow
    ShadowSample shadow = SampleDirectionalLightShadow(Light, ShadowsBuffer, ShadowMap, gBuffer, TemporalTime);

#if CONTACT_SHADOWS
    // Calculate screen-space contact shadow
    float dither = InterleavedGradientNoise(input.Position.xy, FrameIndexMod8);
    float contactShadow = GetContactShadow(gBufferData, gBuffer, Light.Direction, dither);
    shadow.SurfaceShadow = min(shadow.SurfaceShadow, contactShadow);
#endif

	return GetShadowMask(shadow);
}

// Pixel shader for point/spot light shadow rendering
META_PS(true, FEATURE_LEVEL_ES2)
META_PERMUTATION_3(SHADOWS_QUALITY=0,CONTACT_SHADOWS=0,LIGHT_TYPE=0) // Point light
META_PERMUTATION_3(SHADOWS_QUALITY=1,CONTACT_SHADOWS=0,LIGHT_TYPE=0)
META_PERMUTATION_3(SHADOWS_QUALITY=2,CONTACT_SHADOWS=0,LIGHT_TYPE=0)
META_PERMUTATION_3(SHADOWS_QUALITY=3,CONTACT_SHADOWS=0,LIGHT_TYPE=0)
META_PERMUTATION_3(SHADOWS_QUALITY=0,CONTACT_SHADOWS=0,LIGHT_TYPE=0)
META_PERMUTATION_3(SHADOWS_QUALITY=1,CONTACT_SHADOWS=1,LIGHT_TYPE=0)
META_PERMUTATION_3(SHADOWS_QUALITY=2,CONTACT_SHADOWS=1,LIGHT_TYPE=0)
META_PERMUTATION_3(SHADOWS_QUALITY=3,CONTACT_SHADOWS=1,LIGHT_TYPE=0)
META_PERMUTATION_3(SHADOWS_QUALITY=0,CONTACT_SHADOWS=0,LIGHT_TYPE=1) // Spot light
META_PERMUTATION_3(SHADOWS_QUALITY=1,CONTACT_SHADOWS=0,LIGHT_TYPE=1)
META_PERMUTATION_3(SHADOWS_QUALITY=2,CONTACT_SHADOWS=0,LIGHT_TYPE=1)
META_PERMUTATION_3(SHADOWS_QUALITY=3,CONTACT_SHADOWS=0,LIGHT_TYPE=1)
META_PERMUTATION_3(SHADOWS_QUALITY=0,CONTACT_SHADOWS=0,LIGHT_TYPE=1)
META_PERMUTATION_3(SHADOWS_QUALITY=1,CONTACT_SHADOWS=1,LIGHT_TYPE=1)
META_PERMUTATION_3(SHADOWS_QUALITY=2,CONTACT_SHADOWS=1,LIGHT_TYPE=1)
META_PERMUTATION_3(SHADOWS_QUALITY=3,CONTACT_SHADOWS=1,LIGHT_TYPE=1)
float4 PS_LocalLight(Model_VS2PS input) : SV_Target0
{
	// Sample GBuffer
	float2 uv = ProjectClipToUV(input.ScreenPos.xy / input.ScreenPos.w);
	GBufferData gBufferData = GetGBufferData();
	GBufferSample gBuffer = SampleGBuffer(gBufferData, uv);

	// Sample shadow
#if LIGHT_TYPE == 0
    ShadowSample shadow = SamplePointLightShadow(Light, ShadowsBuffer, ShadowMap, gBuffer);
#elif LIGHT_TYPE == 1
    ShadowSample shadow = SampleSpotLightShadow(Light, ShadowsBuffer, ShadowMap, gBuffer);
#else
    ShadowSample shadow = (ShadowSample)0;
#endif

#if CONTACT_SHADOWS
    // Calculate screen-space contact shadow
    float dither = InterleavedGradientNoise(input.ScreenPos.xy, FrameIndexMod8);
    float contactShadow = GetContactShadow(gBufferData, gBuffer, normalize(Light.Position - gBuffer.WorldPos), dither);
    shadow.SurfaceShadow = min(shadow.SurfaceShadow, contactShadow);
#endif

	return GetShadowMask(shadow);
}
