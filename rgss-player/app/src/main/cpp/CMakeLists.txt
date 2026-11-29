cmake_minimum_required(VERSION 3.22.1)
project(rgssfront CXX)

add_library(rgssfront SHARED rgssfront.cpp)
target_include_directories(rgssfront PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_options(rgssfront PRIVATE -O2 -Wall)
target_link_libraries(rgssfront android log aaudio EGL GLESv3)
