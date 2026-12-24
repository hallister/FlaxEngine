// Copyright (c) Wojciech Figat. All rights reserved.

#include "Graphics.h"
#include "GPUDevice.h"
#include "PixelFormatExtensions.h"
#include "RenderTask.h"
#include "Async/GPUTasksManager.h"
#include "Engine/Core/Log.h"
#include "Engine/Core/Config/GraphicsSettings.h"
#include "Engine/Engine/CommandLine.h"
#include "Engine/Engine/Engine.h"
#include "Engine/Engine/EngineService.h"
#include "Engine/Engine/Globals.h"
#include "Engine/Level/Level.h"
#include "Engine/Platform/File.h"
#include "Engine/Platform/FileSystem.h"
#include "Engine/Profiler/ProfilerGPU.h"
#include "Engine/Profiler/ProfilerMemory.h"
#if !USE_EDITOR
#include "Engine/Render2D/Font.h"
#endif

bool Graphics::UseVSync = false;
Quality Graphics::AAQuality = Quality::Medium;
Quality Graphics::SSRQuality = Quality::Medium;
Quality Graphics::SSAOQuality = Quality::Medium;
Quality Graphics::VolumetricFogQuality = Quality::High;
Quality Graphics::ShadowsQuality = Quality::Medium;
Quality Graphics::ShadowMapsQuality = Quality::Medium;
float Graphics::ShadowUpdateRate = 1.0f;
bool Graphics::AllowCSMBlending = false;
Quality Graphics::GlobalSDFQuality = Quality::High;
Quality Graphics::GIQuality = Quality::High;
float Graphics::GIProbesSpacing = 100;
bool Graphics::GICascadesBlending = false;
int32 Graphics::GlobalSurfaceAtlasResolution = 2048;
PostProcessSettings Graphics::PostProcessSettings;
bool Graphics::GammaColorSpace = true;
bool Graphics::PreferredRendererFailed = false;
bool Graphics::SpreadWorkload = true;
#if !BUILD_RELEASE || USE_EDITOR
float Graphics::TestValue = 0.0f;
#endif
float Graphics::MotionVectors::MinObjectScreenSize = 0.02f;
float Graphics::Shadows::MinObjectPixelSize = 2.0f;
bool Graphics::PostProcessing::ColorGradingVolumeLUT = true;

#if GRAPHICS_API_NULL
extern GPUDevice* CreateGPUDeviceNull();
#endif
#if GRAPHICS_API_VULKAN
extern GPUDevice* CreateGPUDeviceVulkan();
#endif
#if GRAPHICS_API_DIRECTX11
extern GPUDevice* CreateGPUDeviceDX11();
#endif
#if GRAPHICS_API_DIRECTX12
extern GPUDevice* CreateGPUDeviceDX12();
#endif

class GraphicsService : public EngineService
{
public:
    GraphicsService()
        : EngineService(TEXT("Graphics"), -40)
    {
    }

    bool Init() override;
    void Update() override;
    void BeforeExit() override;
    void Dispose() override;
};

GraphicsService GraphicsServiceInstance;

namespace
{
    // Added after the renderer name in the file while the game starts with it. Found at the next start, it means that the last one crashed.
    const Char* PreferredRendererStartingSuffix = TEXT(" (starting)");

    RendererType PreferredRenderer = RendererType::Unknown;
    bool PreferredRendererLoaded = false;
    bool PreferredRendererStarting = false;
    bool PreferredRendererPresented = false;

    String GetPreferredRendererPath()
    {
        return Globals::ProductLocalFolder / TEXT("PreferredRenderer.txt");
    }

    // Reads the saved renderer, returns true if the last start with it hasn't been completed
    bool LoadPreferredRenderer()
    {
        PreferredRendererLoaded = true;
        PreferredRenderer = RendererType::Unknown;
        const String path = GetPreferredRendererPath();
        String name;
        if (!FileSystem::FileExists(path) || File::ReadAllText(path, name))
            return false;
        name = name.TrimTrailing();
        const StringView suffix(PreferredRendererStartingSuffix);
        const bool starting = name.EndsWith(suffix);
        if (starting)
            name = name.Left(name.Length() - suffix.Length());
        for (int32 i = 1; i < (int32)RendererType::MAX; i++)
        {
            if (name == ::ToString((RendererType)i))
            {
                PreferredRenderer = (RendererType)i;
                return starting;
            }
        }
        return false;
    }

    void SavePreferredRenderer()
    {
        const String path = GetPreferredRendererPath();
        if (PreferredRenderer == RendererType::Unknown)
        {
            if (FileSystem::FileExists(path) && FileSystem::DeleteFile(path))
                LOG(Warning, "Failed to clear the preferred renderer at '{0}'", path);
            return;
        }
        if (!FileSystem::DirectoryExists(Globals::ProductLocalFolder))
            FileSystem::CreateDirectory(Globals::ProductLocalFolder);
        String text(::ToString(PreferredRenderer));
        if (PreferredRendererStarting)
            text += PreferredRendererStartingSuffix;
        if (File::WriteAllText(path, text, Encoding::ANSI))
            LOG(Warning, "Failed to save the preferred renderer to '{0}'", path);
    }
}

RendererType Graphics::GetPreferredRenderer()
{
    if (!PreferredRendererLoaded)
        LoadPreferredRenderer();
    return PreferredRenderer;
}

void Graphics::SetPreferredRenderer(RendererType value)
{
    if (value >= RendererType::MAX)
        value = RendererType::Unknown;
    if (value == GetPreferredRenderer())
        return;
    PreferredRenderer = value;
    PreferredRendererStarting = false;
    SavePreferredRenderer();
}

// The start with the preferred renderer is done once a frame with the first scene is presented (splash screen is drawn before it)
void OnPreferredRendererPresent(RenderTask* task)
{
    PreferredRendererPresented = true;
}

void OnPreferredRendererSceneLoaded(Scene* scene, const Guid& sceneId)
{
    if (PreferredRendererStarting && MainRenderTask::Instance)
    {
        MainRenderTask::Instance->Present.Unbind<OnPreferredRendererPresent>();
        MainRenderTask::Instance->Present.Bind<OnPreferredRendererPresent>();
    }
}

void EndPreferredRendererStart()
{
    Level::SceneLoaded.Unbind<OnPreferredRendererSceneLoaded>();
    if (MainRenderTask::Instance)
        MainRenderTask::Instance->Present.Unbind<OnPreferredRendererPresent>();
    PreferredRendererPresented = false;
    if (PreferredRendererStarting)
    {
        PreferredRendererStarting = false;
        SavePreferredRenderer();
    }
}

void GraphicsService::Update()
{
    if (PreferredRendererPresented)
        EndPreferredRendererStart();
}

void GraphicsSettings::Apply()
{
    Graphics::UseVSync = UseVSync;
    Graphics::AAQuality = AAQuality;
    Graphics::SSRQuality = SSRQuality;
    Graphics::SSAOQuality = SSAOQuality;
    Graphics::VolumetricFogQuality = VolumetricFogQuality;
    Graphics::ShadowsQuality = ShadowsQuality;
    Graphics::ShadowMapsQuality = ShadowMapsQuality;
    Graphics::AllowCSMBlending = AllowCSMBlending;
    Graphics::GlobalSDFQuality = GlobalSDFQuality;
    Graphics::GIQuality = GIQuality;
    Graphics::GIProbesSpacing = GIProbesSpacing;
    Graphics::GICascadesBlending = GICascadesBlending;
    Graphics::GlobalSurfaceAtlasResolution = GlobalSurfaceAtlasResolution;
    Graphics::PostProcessSettings = ::PostProcessSettings();
    Graphics::PostProcessSettings.BlendWith(PostProcessSettings, 1.0f);
    Graphics::GammaColorSpace = GammaColorSpace;
#if !USE_EDITOR // OptionsModule handles fallback fonts in Editor
    Font::FallbackFonts = FallbackFonts;
#endif
}

void Graphics::DisposeDevice()
{
    if (GPUDevice::Instance)
    {
        // Clean any danging pointer to last task (might stay if engine is disposing after crash)
        GPUDevice::Instance->CurrentTask = nullptr;

        GPUDevice::Instance->Dispose();
        LOG_FLUSH();
        Delete(GPUDevice::Instance);
        GPUDevice::Instance = nullptr;
    }
}

bool GraphicsService::Init()
{
    ASSERT(GPUDevice::Instance == nullptr);
    PROFILE_MEM(Graphics);

    // Create and initialize graphics device
    LOG_FLOOR();
    LOG(Info, "Creating Graphics Device...");
    PixelFormatExtensions::Init();
    GPUDevice* device = nullptr;

    // Use the backend picked for the game, unless the command line forces one
    RendererType preferred = RendererType::Unknown;
#if !USE_EDITOR
    const auto& options = CommandLine::Options;
    if (!options.Null.IsTrue() && !options.Vulkan.IsTrue() && !options.D3D12.IsTrue() && !options.D3D11.IsTrue() && !options.D3D10.IsTrue())
    {
        if (LoadPreferredRenderer())
        {
            // Don't let a renderer that crashes break every start of the game
            LOG(Warning, "The last start with {0} hasn't been completed. Using the default renderer.", ::ToString(PreferredRenderer));
            Graphics::PreferredRendererFailed = true;
            PreferredRenderer = RendererType::Unknown;
            SavePreferredRenderer();
        }
        preferred = PreferredRenderer;
        if (preferred != RendererType::Unknown)
        {
            LOG(Info, "Preferred renderer: {0}", ::ToString(preferred));
            PreferredRendererStarting = true;
            SavePreferredRenderer();
            Level::SceneLoaded.Bind<OnPreferredRendererSceneLoaded>();
        }
    }
#endif

    // Null
    if (!device && CommandLine::Options.Null.IsTrue())
    {
#if GRAPHICS_API_NULL
        device = CreateGPUDeviceNull();
#else
        LOG(Warning, "Null backend not available");
#endif
    }

    // Vulkan
    if (!device && (CommandLine::Options.Vulkan.IsTrue() || preferred == RendererType::Vulkan))
    {
#if GRAPHICS_API_VULKAN
        device = CreateGPUDeviceVulkan();
#else
        LOG(Warning, "Vulkan backend not available");
#endif
    }

    // DirectX 12
    if (!device && (CommandLine::Options.D3D12.IsTrue() || preferred == RendererType::DirectX12))
    {
#if GRAPHICS_API_DIRECTX12
        if (Platform::IsWindows10())
        {
            device = CreateGPUDeviceDX12();
        }
#else
        LOG(Warning, "DirectX 12 backend not available");
#endif
    }

    // DirectX 11 and DirectX 10
    if (!device && (CommandLine::Options.D3D11.IsTrue() || CommandLine::Options.D3D10.IsTrue() || preferred == RendererType::DirectX11))
    {
#if GRAPHICS_API_DIRECTX11
        device = CreateGPUDeviceDX11();
#else
        LOG(Warning, "DirectX 11 backend not available");
#endif
    }

    // Platform default
    if (!device)
    {
#if GRAPHICS_API_DIRECTX11
        if (!device)
            device = CreateGPUDeviceDX11();
#endif
#if GRAPHICS_API_DIRECTX12
        if (!device && Platform::IsWindows10())
            device = CreateGPUDeviceDX12();
#endif
#if GRAPHICS_API_VULKAN
        if (!device)
            device = CreateGPUDeviceVulkan();
#endif
#if GRAPHICS_API_PS4
        extern GPUDevice* CreateGPUDevicePS4();
        if (!device)
            device = CreateGPUDevicePS4();
#endif
#if GRAPHICS_API_PS5
        extern GPUDevice* CreateGPUDevicePS5();
        if (!device)
            device = CreateGPUDevicePS5();
#endif
#if GRAPHICS_API_WEBGPU
        extern GPUDevice* CreateGPUDeviceWebGPU();
        if (!device)
            device = CreateGPUDeviceWebGPU();
#endif
    }

    // Null as a fallback
#if GRAPHICS_API_NULL
    if (!device)
        device = CreateGPUDeviceNull();
#endif

    if (device == nullptr)
    {
        return true;
    }
    GPUDevice::Instance = device;
    LOG(Info, "GPU Device created: {}", device->GetAdapter()->GetDescription());
    LOG(Info, "Renderer: {}, Shader Profile: {}, Feature Level: {}, Driver: {}",
        ::ToString(device->GetRendererType()),
        ::ToString(device->GetShaderProfile()),
        ::ToString(device->GetFeatureLevel()),
        device->GetAdapter()->GetDriverVersion().ToString()
    );

    // Initialize
    if (device->IsDebugToolAttached
#if USE_EDITOR || !BUILD_RELEASE
        || CommandLine::Options.ShaderProfile.IsTrue()
        || CommandLine::Options.GPUDebug.IsTrue()
#endif
#if USE_EDITOR
        || CommandLine::Options.ShaderDebug.IsTrue()
#endif
        )
    {
#if !USE_EDITOR && BUILD_RELEASE && !PLATFORM_CONSOLE
        // Block graphics debugging to protect contents
        Platform::Fatal(TEXT("Graphics debugger attached."));
#endif
#if COMPILE_WITH_PROFILER
        // Auto-enable GPU events
        ProfilerGPU::EventsEnabled = true;
#endif
    }
    if (device->LoadContent())
    {
        return true;
    }
    LOG_FLOOR();

    return false;
}

void GraphicsService::BeforeExit()
{
    // Closing the game early is not a crash
    if (PreferredRendererStarting && Engine::FatalError == FatalErrorType::None)
        EndPreferredRendererStart();

    if (GPUDevice::Instance)
    {
        // Start disposing
        GPUDevice::Instance->GetTasksManager()->Dispose();
    }
}

void GraphicsService::Dispose()
{
    // Device is disposed AFTER Content (faster and safer because there is no assets so there is less gpu resources to cleanup)
}

#if PLATFORM_WEB && !GRAPHICS_API_WEBGPU
// Fix missing method when using Null backend on Web
void SetWebGPUTextureViewSampler(GPUTextureView* view, uint32 samplerType)
{
}
#endif
