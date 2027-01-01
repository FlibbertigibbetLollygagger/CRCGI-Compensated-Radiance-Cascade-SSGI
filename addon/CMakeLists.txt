cmake_minimum_required(VERSION 3.20)
project(CRCGI CXX)

# CRCGI v5.0 add-ons:
#   CRCGI_Addon.addon64 / .addon32   the compute offload (Compute Shader\), with shader exclusion, translucent layers and the tools
#   CRCGI_Pixel_Addon.addon64 / .addon32     the optional add-on for the pixel-shader effects (Pixel Shaders\): shader exclusion and the
#                                           tools, no compute (no glslang or SPIRV-Cross either)
option(CRCGI_BUILD_COMPUTE "Build the compute add-on" ON)
option(CRCGI_BUILD_PIXEL "Build the pixel-shader add-on" ON)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
# Static CRT for the add-on and glslang alike (the add-on imports KERNEL32 only).
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

# Path to a checkout of https://github.com/crosire/reshade (the folder that contains include/ and deps/imgui).
# Use the SAME ReShade revision as the one you run: the add-on API and the bundled ImGui must match it (reshade_overlay.hpp
# refuses any other ImGui version at compile time).
set(RESHADE_DIR "" CACHE PATH "ReShade source checkout")
# Optional pin: the tag or commit this build must use. Empty = accept whatever RESHADE_DIR holds (the revision is still recorded).
set(RESHADE_EXPECTED_REF "" CACHE STRING "Required ReShade tag or commit (empty = do not enforce)")

if(NOT RESHADE_DIR)
  message(FATAL_ERROR "Set -DRESHADE_DIR=<path to the ReShade source checkout>")
endif()
foreach(required include/reshade.hpp include/reshade_events.hpp deps/imgui/imgui.h)
  if(NOT EXISTS "${RESHADE_DIR}/${required}")
    message(FATAL_ERROR "RESHADE_DIR is missing ${required} (check the path, and that the deps/imgui submodule is checked out)")
  endif()
endforeach()

# Record the exact ReShade revision (shown in the log line the add-on writes when it loads).
set(RESHADE_REVISION "unknown")
find_package(Git QUIET)
if(GIT_FOUND AND EXISTS "${RESHADE_DIR}/.git")
  execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${RESHADE_DIR}" rev-parse HEAD
                  OUTPUT_VARIABLE RESHADE_REVISION OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
  execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${RESHADE_DIR}" describe --tags --always
                  OUTPUT_VARIABLE RESHADE_DESCRIBE OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
  if(RESHADE_EXPECTED_REF)
    execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${RESHADE_DIR}" rev-parse "${RESHADE_EXPECTED_REF}^{commit}"
                    OUTPUT_VARIABLE RESHADE_EXPECTED_SHA OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
    if(NOT RESHADE_EXPECTED_SHA STREQUAL RESHADE_REVISION)
      message(FATAL_ERROR "RESHADE_DIR is at ${RESHADE_REVISION}, but RESHADE_EXPECTED_REF=${RESHADE_EXPECTED_REF} is '${RESHADE_EXPECTED_SHA}'")
    endif()
  endif()
endif()
message(STATUS "Building against ReShade ${RESHADE_DESCRIBE} (${RESHADE_REVISION})")

if(CMAKE_SIZEOF_VOID_P EQUAL 8)
  set(CRCGI_ADDON_SUFFIX ".addon64")
else()
  set(CRCGI_ADDON_SUFFIX ".addon32")   # 32-bit games (build with -A Win32)
endif()

function(crcgi_addon_options target)
  target_include_directories(${target} SYSTEM PRIVATE "${RESHADE_DIR}/include" "${RESHADE_DIR}/deps/imgui")
  target_compile_definitions(${target} PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN "CRCGI_RESHADE_REVISION=\"${RESHADE_REVISION}\"")
  if(MSVC)
    # Warnings are reviewed, not silenced; ReShade's, ImGui's and glslang's headers are external.
    target_compile_options(${target} PRIVATE /W4 /permissive- /utf-8 /Zc:__cplusplus /external:W0)
    if(NOT CMAKE_CXX_COMPILER_ID STREQUAL "Clang")
      target_compile_options(${target} PRIVATE /external:anglebrackets)
    endif()
  endif()
  set_target_properties(${target} PROPERTIES PREFIX "" SUFFIX "${CRCGI_ADDON_SUFFIX}")
endfunction()

if(CRCGI_BUILD_PIXEL)
  # ReShade's own state tracking (examples/utils, BSD-3-Clause OR MIT): the game's state is bound again after the effects render
  # in the middle of the frame.
  add_library(CRCGI_Pixel_Addon SHARED
    Pixel/PixelMain.cpp Pixel/PixelOverlay.hpp Pixel/PixelOverlay.cpp
    Core/AddonTypes.hpp Core/Paths.hpp Core/EffectDefinitions.hpp Core/DepthPolarity.hpp Core/DepthSample.hpp Core/DepthPolarity.cpp
    Core/DepthAnalysis.hpp Core/DepthAnalysis.cpp Core/DepthSetup.hpp Core/DepthSetup.cpp
    UIExclusion/ShaderTracker.hpp UIExclusion/ShaderTracker.cpp
    UIExclusion/ProfileStorage.hpp UIExclusion/ProfileStorage.cpp
    UI/Widgets.hpp UI/PresetFiles.hpp UI/QualitySettings.hpp UI/QualitySettings.cpp
    "${RESHADE_DIR}/examples/utils/state_tracking.cpp")
  target_include_directories(CRCGI_Pixel_Addon SYSTEM PRIVATE "${RESHADE_DIR}/examples/utils")
  set_source_files_properties("${RESHADE_DIR}/examples/utils/state_tracking.cpp" PROPERTIES COMPILE_OPTIONS "/wd4100")
  crcgi_addon_options(CRCGI_Pixel_Addon)
endif()

if(NOT CRCGI_BUILD_COMPUTE)
  return()
endif()

# glslang compiles the kernels for Vulkan. Pinned: 16.6.0 is the version the kernels are tested with, and its HLSL front end is
# announced to be removed in glslang's next major version.
include(FetchContent)
set(ENABLE_HLSL ON CACHE BOOL "" FORCE)
set(ENABLE_OPT OFF CACHE BOOL "" FORCE)
set(ENABLE_SPVREMAPPER OFF CACHE BOOL "" FORCE)
set(ENABLE_GLSLANG_BINARIES OFF CACHE BOOL "" FORCE)
set(GLSLANG_TESTS OFF CACHE BOOL "" FORCE)
set(GLSLANG_ENABLE_INSTALL OFF CACHE BOOL "" FORCE)
set(BUILD_EXTERNAL OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
FetchContent_Declare(glslang GIT_REPOSITORY https://github.com/KhronosGroup/glslang.git GIT_TAG 16.6.0 GIT_SHALLOW TRUE)
FetchContent_MakeAvailable(glslang)

# SPIRV-Cross turns the SPIR-V of a kernel into GLSL for OpenGL (only its GLSL back end is built).
set(SPIRV_CROSS_CLI OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_TESTS OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_HLSL OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_MSL OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_CPP OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_REFLECT OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_C_API OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_UTIL OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_SHARED OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_STATIC ON CACHE BOOL "" FORCE)
FetchContent_Declare(spirv_cross GIT_REPOSITORY https://github.com/KhronosGroup/SPIRV-Cross.git GIT_TAG vulkan-sdk-1.4.321.0 GIT_SHALLOW TRUE)
FetchContent_MakeAvailable(spirv_cross)

add_library(CRCGI_Addon SHARED
  Main.cpp
  Core/AddonTypes.hpp Core/ApiTranslation.hpp Core/ApiTranslation.cpp Core/ExprEval.hpp Core/ExprEval.cpp
  Manifest/ManifestLoader.hpp Manifest/ManifestLoader.cpp
  Compute/ShaderCompiler.hpp Compute/ShaderCompiler.cpp
  Compute/ComputeDevice.hpp Compute/ComputeDevice.cpp
  UIExclusion/MaskKernel.hpp
  UIExclusion/ShaderTracker.hpp UIExclusion/ShaderTracker.cpp
  UIExclusion/ProfileStorage.hpp UIExclusion/ProfileStorage.cpp
  UI/OverlayUI.hpp UI/OverlayUI.cpp UI/TabUIExclusion.cpp UI/TabOptimization.cpp UI/TabDiagnostics.cpp UI/TabNerds.cpp
  UI/NerdsInfo.hpp UI/Widgets.hpp UI/PresetFiles.hpp UI/QualitySettings.hpp UI/QualitySettings.cpp
  Core/Paths.hpp Core/EffectDefinitions.hpp Core/DepthPolarity.hpp Core/DepthSample.hpp Core/DepthPolarity.cpp
    Core/DepthAnalysis.hpp Core/DepthAnalysis.cpp Core/DepthSetup.hpp Core/DepthSetup.cpp)
crcgi_addon_options(CRCGI_Addon)
target_compile_definitions(CRCGI_Addon PRIVATE ENABLE_HLSL)
target_link_libraries(CRCGI_Addon PRIVATE glslang glslang-default-resource-limits SPIRV spirv-cross-glsl spirv-cross-core)
target_include_directories(CRCGI_Addon PRIVATE ${spirv_cross_SOURCE_DIR})
