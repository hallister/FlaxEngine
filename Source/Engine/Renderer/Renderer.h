// Copyright (c) Wojciech Figat. All rights reserved.

#pragma once

#include "Engine/Scripting/ScriptingObject.h"

class GPUContext;
class GPUTexture;
class GPUTextureView;
class GPUBufferView;
struct RenderContext;
struct RenderContextBatch;
class RenderTask;
class SceneRenderTask;
class MaterialBase;
class Actor;
class Light;

/// <summary>
/// High-level rendering service.
/// </summary>
API_CLASS(Static) class FLAXENGINE_API Renderer
{
    DECLARE_SCRIPTING_TYPE_NO_SPAWN(Renderer);
public:
    /// <summary>
    /// Determines whether the scene rendering system is ready (all shaders are loaded and helper resources are ready).
    /// </summary>
    static bool IsReady();

    /// <summary>
    /// Performs rendering for the input task.
    /// </summary>
    /// <param name="task">The scene rendering task.</param>
    API_FUNCTION() static void Render(SceneRenderTask* task);

    /// <summary>
    /// Draws scene objects depth (to the output Z buffer). The output must be depth texture to write hardware depth to it.
    /// </summary>
    /// <param name="context">The GPU commands context to use.</param>
    /// <param name="task">Render task to use it's view description and the render buffers.</param>
    /// <param name="output">The output texture. Must be valid and created.</param>
    /// <param name="customActors">The custom set of actors to render. If empty, the loaded scenes will be rendered.</param>
    API_FUNCTION() static void DrawSceneDepth(GPUContext* context, SceneRenderTask* task, GPUTexture* output, const Array<Actor*, HeapAllocation>& customActors);

    /// <summary>
    /// Draws postFx material to the render target.
    /// </summary>
    /// <param name="context">The GPU commands context to use.</param>
    /// <param name="renderContext">The rendering context.</param>
    /// <param name="material">The material to render. It must be a post fx material.</param>
    /// <param name="output">The output texture. Must be valid and created.</param>
    /// <param name="input">The input texture. It's optional.</param>
    API_FUNCTION() static void DrawPostFxMaterial(GPUContext* context, API_PARAM(Ref) const RenderContext& renderContext, MaterialBase* material, GPUTexture* output, GPUTextureView* input);

    /// <summary>
    /// Gets the shadow maps atlas texture with shadows of all lights in the frame. Can be used after shadow maps rendering (eg. inside postFx) to sample shadows in custom shaders via functions from ShadowsSampling.hlsl. When sampling at a custom location (without surface normal), define LIGHTING_NO_DIRECTIONAL as 1 before including it.
    /// </summary>
    /// <param name="renderContext">The rendering context.</param>
    /// <returns>The shadow maps atlas (depth texture), or null if there are no shadows rendered in this frame.</returns>
    API_FUNCTION() static GPUTexture* GetShadowMapAtlas(API_PARAM(Ref) const RenderContext& renderContext);

    /// <summary>
    /// Gets the buffer with shadows projection data of all lights in the frame (see LoadShadowsBuffer in ShadowsCommon.hlsl). Shadow projections are relative to the render view origin (RenderView.Origin).
    /// </summary>
    /// <param name="renderContext">The rendering context.</param>
    /// <returns>The shadows buffer (typed buffer of float4), or null if there are no shadows rendered in this frame.</returns>
    API_FUNCTION() static GPUBufferView* GetShadowsBuffer(API_PARAM(Ref) const RenderContext& renderContext);

    /// <summary>
    /// Gets the address of the light's shadow data inside the shadows buffer (LightData.ShadowsBufferAddress in shaders).
    /// </summary>
    /// <param name="renderContext">The rendering context.</param>
    /// <param name="light">The light (directional, point or spot).</param>
    /// <returns>The shadow data address, or 0 if the light has no shadow in this frame (eg. it's culled or doesn't cast shadows).</returns>
    API_FUNCTION() static uint32 GetShadowsBufferAddress(API_PARAM(Ref) const RenderContext& renderContext, const Light* light);

    /// <summary>
    /// Invoked drawing of the scene objects (collects draw calls into RenderList for a given RenderContext).
    /// </summary>
    /// <param name="renderContext">The rendering context.</param>
    /// <param name="customActors">The custom set of actors to render. If empty, the loaded scenes will be rendered.</param>
    API_FUNCTION() static void DrawActors(API_PARAM(Ref) RenderContext& renderContext, API_PARAM(DefaultValue=null) const Array<Actor*, HeapAllocation>& customActors);

    /// <summary>
    /// Invoked drawing of the scene objects (collects draw calls into RenderList for all contexts in a batch).
    /// </summary>
    /// <param name="renderContextBatch">The rendering context batch.</param>
    /// <param name="customActors">The custom set of actors to render. If empty, the loaded scenes will be rendered.</param>
    API_FUNCTION() static void DrawActors(API_PARAM(Ref) RenderContextBatch& renderContextBatch, API_PARAM(DefaultValue=null) const Array<Actor*, HeapAllocation>& customActors);
};
