# Builds the Bergamot engine (Mozilla's `inference` directory, fetched and
# patched by build.rs) together with Rimu's C interface to it.
cmake_minimum_required(VERSION 3.16)
project(rimu_bergamot CXX C)

if(NOT DEFINED BERGAMOT_SOURCE_DIR)
  message(FATAL_ERROR "BERGAMOT_SOURCE_DIR must point at the engine's inference directory")
endif()

set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(GIT_SUBMODULE OFF CACHE BOOL "" FORCE)
set(COMPILE_CUDA OFF CACHE BOOL "" FORCE)
set(USE_MKL OFF CACHE BOOL "" FORCE)
set(USE_FBGEMM OFF CACHE BOOL "" FORCE)
set(COMPILE_SERVER OFF CACHE BOOL "" FORCE)
set(COMPILE_TESTS OFF CACHE BOOL "" FORCE)
set(COMPILE_EXAMPLES OFF CACHE BOOL "" FORCE)
set(SSPLIT_USE_INTERNAL_PCRE2 ON CACHE BOOL "" FORCE)

add_subdirectory(${BERGAMOT_SOURCE_DIR} engine)

add_library(rimu_bergamot_shim STATIC shim.cpp)
target_link_libraries(rimu_bergamot_shim PRIVATE bergamot-translator-source)
# The engine's headers need C++17, as the engine sets for its own files.
set_target_properties(rimu_bergamot_shim PROPERTIES CXX_STANDARD 17 CXX_STANDARD_REQUIRED ON)
