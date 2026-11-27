cmake_minimum_required(VERSION 3.24)
project(muscriptor_worker LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# The upstream checkout is intentionally not vendored. Clone it at the pinned
# commit into cpp-research/muscriptor.cpp (see docs/BUILD_WORKER.md), or pass
# -DMUSCRIPTOR_SOURCE_DIR=<absolute path>.
set(MUSCRIPTOR_SOURCE_DIR "${CMAKE_CURRENT_LIST_DIR}/../cpp-research/muscriptor.cpp"
    CACHE PATH "Pinned upstream muscriptor.cpp checkout")
if(NOT EXISTS "${MUSCRIPTOR_SOURCE_DIR}/cpp/CMakeLists.txt")
  message(FATAL_ERROR
    "muscriptor.cpp sources not found in ${MUSCRIPTOR_SOURCE_DIR}.\n"
    "Clone https://github.com/DamRsn/muscriptor.cpp at commit "
    "8589219cc3b584bce970f95aec2ec4a04e53b280 into cpp-research/muscriptor.cpp "
    "or pass -DMUSCRIPTOR_SOURCE_DIR=<path>.")
endif()

set(MUSCRIPTOR_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(MUSCRIPTOR_BUILD_BENCH OFF CACHE BOOL "" FORCE)

add_subdirectory("${MUSCRIPTOR_SOURCE_DIR}/cpp" muscriptor)

add_executable(muscriptor-worker worker.cpp)
set_target_properties(muscriptor-worker PROPERTIES OUTPUT_NAME muscriptor_worker)
target_link_libraries(muscriptor-worker PRIVATE muscriptor_ggml)

find_package(Threads REQUIRED)
target_link_libraries(muscriptor-worker PRIVATE Threads::Threads)

if(WIN32)
  target_compile_definitions(muscriptor-worker PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
endif()
