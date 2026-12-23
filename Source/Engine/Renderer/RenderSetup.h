// Copyright (c) Wojciech Figat. All rights reserved.

#pragma once

#include "Engine/Graphics/RenderTask.h"

/// <summary>
/// The utility container for rendering setup configuration. Allows to properly decide about using certain render features (eg. motion vectors, TAA jitter) before rendering happens.
/// </summary>
struct FLAXENGINE_API RenderSetup
{
    RenderingUpscaleLocation UpscaleLocation = RenderingUpscaleLocation::DuringAntiAliasing;
    float RenderScale = 1.0f;
    float MaterialTextureMipBias = 0.0f;
    int32 TemporalAAJitterSamples = 8; // Length of the jitter sequence, temporal upscalers use more samples at lower render scales
    bool UseShadows = false;
    bool UseMotionVectors = false;
    bool UseTemporalAAJitter = false;
    bool UseGlobalSDF = false;
    bool UseGlobalSurfaceAtlas = false;
    bool UseVolumetricFog = false;
};
