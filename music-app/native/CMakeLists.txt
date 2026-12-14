cmake_minimum_required(VERSION 3.10)
project(pmdwav C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# 古いコードなので警告は全部黙らせる
set(CMAKE_C_FLAGS   "${CMAKE_C_FLAGS} -O3 -w -fvisibility=hidden")
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -O3 -w -fvisibility=hidden -Wno-c++11-narrowing -Wno-error")

set(PM ${CMAKE_CURRENT_SOURCE_DIR}/pmdmini)

add_library(pmdwav SHARED
    pmd_wav.c
    midsynth.c
    dew.c
    bfm.c
    gba.c
    chip.cpp
    gme/Blip_Buffer.cpp
    gme/Classic_Emu.cpp
    gme/Data_Reader.cpp
    gme/Dual_Resampler.cpp
    gme/Effects_Buffer.cpp
    gme/Fir_Resampler.cpp
    gme/Gme_File.cpp
    gme/M3u_Playlist.cpp
    gme/Multi_Buffer.cpp
    gme/Music_Emu.cpp
    gme/Nes_Apu.cpp
    gme/Nes_Cpu.cpp
    gme/Nes_Fds_Apu.cpp
    gme/Nes_Fme7_Apu.cpp
    gme/Nes_Namco_Apu.cpp
    gme/Nes_Oscs.cpp
    gme/Nes_Vrc6_Apu.cpp
    gme/Nes_Vrc7_Apu.cpp
    gme/Nsf_Emu.cpp
    gme/Nsfe_Emu.cpp
    gme/Snes_Spc.cpp
    gme/Spc_Cpu.cpp
    gme/Spc_Dsp.cpp
    gme/Spc_Emu.cpp
    gme/Spc_Filter.cpp
    gme/gme.cpp
    gme/ext/emu2413.c
    mdrv2.cpp
    pc98drv.cpp
    x86emu.cpp
    ${PM}/pmdmini.c
    ${PM}/fmgen/file.cpp
    ${PM}/fmgen/fmtimer.cpp
    ${PM}/fmgen/opna.cpp
    ${PM}/fmgen/fmgen.cpp
    ${PM}/fmgen/opm.cpp
    ${PM}/fmgen/psg.cpp
    ${PM}/pmdwin/opnaw.cpp
    ${PM}/pmdwin/p86drv.cpp
    ${PM}/pmdwin/pmdwin.cpp
    ${PM}/pmdwin/ppsdrv.cpp
    ${PM}/pmdwin/ppz8l.cpp
    ${PM}/pmdwin/table.cpp
    ${PM}/pmdwin/util.cpp
)

# game-music-emu 用（Android はリトルエンディアン）
target_compile_definitions(pmdwav PRIVATE BLARGG_LITTLE_ENDIAN=1)

target_include_directories(pmdwav PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${PM}
    ${PM}/fmgen
    ${PM}/pmdwin
)

# Android 15 以降の16KBページ端末でも読み込めるようにする
target_link_options(pmdwav PRIVATE -Wl,-z,max-page-size=16384)

# midsynth.c (sinf/tanhf など)
target_link_libraries(pmdwav m)
