# Pinned standalone LibRaw build; no download or Python at configure/runtime.
set(SPEKTRALAB_LIBRAW_SOURCE "${SPEKTRALAB_DEPS_DIR}/LibRaw-0.22.2" CACHE PATH "Extracted official LibRaw 0.22.2 source")
if(NOT EXISTS "${SPEKTRALAB_LIBRAW_SOURCE}/libraw/libraw.h")
    message(FATAL_ERROR "Native RAW requires LibRaw 0.22.2; run engine/setup-libraw.ps1 (Windows) or engine/setup-libraw.sh (POSIX) and set SPEKTRALAB_LIBRAW_SOURCE")
endif()
file(STRINGS "${SPEKTRALAB_LIBRAW_SOURCE}/libraw/libraw_version.h" libraw_version REGEX "^#define LIBRAW_(MAJOR|MINOR|PATCH)_VERSION")
list(FIND libraw_version "#define LIBRAW_MAJOR_VERSION 0" libraw_major)
list(FIND libraw_version "#define LIBRAW_MINOR_VERSION 22" libraw_minor)
list(FIND libraw_version "#define LIBRAW_PATCH_VERSION 2" libraw_patch)
if(libraw_major EQUAL -1 OR libraw_minor EQUAL -1 OR libraw_patch EQUAL -1)
    message(FATAL_ERROR "This RAW integration is validated with LibRaw 0.22.2 only")
endif()
file(GLOB_RECURSE libraw_sources CONFIGURE_DEPENDS "${SPEKTRALAB_LIBRAW_SOURCE}/src/*.cpp")
# *_ph.cpp are replacement placeholders for LibRaw's no-postprocessing build,
# not extra implementations. Including them beside the real processing units
# makes small metadata-only consumers fail with duplicate symbols.
list(FILTER libraw_sources EXCLUDE REGEX "/[^/]*_ph\\.cpp$")
# Keep the vendor tree untouched. On the pinned MinGW build there is no
# libgomp. Change only the outer AHD row scheduler, keeping all four LibRaw
# tile kernels, border handling, CFA, colour math and other decoders intact.
option(FM_PARALLEL_AHD "Bounded parallel Bayer tile rows for Windows" ON)
if(WIN32 AND MINGW AND FM_PARALLEL_AHD)
    set(ahd_input "${SPEKTRALAB_LIBRAW_SOURCE}/src/demosaic/ahd_demosaic.cpp")
    set(ahd_output "${CMAKE_CURRENT_BINARY_DIR}/fm_ahd.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${ahd_input}")
    file(SHA256 "${ahd_input}" ahd_sha)
    if(ahd_sha STREQUAL "5445b43a06543f2117cc3a0123e14c7b136cdc7fd92dc64d9af63671a66a6688")
        file(READ "${ahd_input}" ahd)
        # The generated TU keeps the upstream copyright and license header.
        string(REPLACE "../../internal/dcraw_defs.h" "internal/dcraw_defs.h" ahd "${ahd}")
        string(REPLACE "int buffer_count = 1;" "int buffer_count = fm_ahd_workers(height, callbacks.progress_cb != nullptr);" ahd "${ahd}")
        string(REPLACE "for (int top = 2; top < height - 5; top += LIBRAW_AHD_TILE - 6)"
            "fm_ahd_rows(buffer_count, height, LIBRAW_AHD_TILE - 6, [&](int lane, int top)" ahd "${ahd}")
        string(REPLACE "char* buffer = buffers[0];" "char* buffer = buffers[lane];" ahd "${ahd}")
        string(REPLACE "    }\n\n    free_omp_buffers" "    });\n\n    free_omp_buffers" ahd "${ahd}")
        string(REPLACE "char** buffers = malloc_omp_buffers(buffer_count, buffer_size);"
            "FmAhdScratch buffers(buffer_count, buffer_size); if(!buffer_count) throw LIBRAW_EXCEPTION_ALLOC;" ahd "${ahd}")
        string(REPLACE "free_omp_buffers(buffers, buffer_count);" "/* FmAhdScratch owns buffers */" ahd "${ahd}")
        file(CONFIGURE OUTPUT "${ahd_output}" CONTENT "#include \"fm_ahd.hpp\"\n@ahd@" @ONLY)
        list(REMOVE_ITEM libraw_sources "${ahd_input}")
        list(APPEND libraw_sources "${ahd_output}")
        set_source_files_properties("${ahd_output}" PROPERTIES INCLUDE_DIRECTORIES "${CMAKE_CURRENT_LIST_DIR}")
    else()
        message(STATUS "Different LibRaw source; retaining its original AHD scheduler")
    endif()
endif()
include("${CMAKE_CURRENT_LIST_DIR}/RawRows.cmake")
add_library(spk_libraw STATIC ${libraw_sources})
target_include_directories(spk_libraw PUBLIC "${SPEKTRALAB_LIBRAW_SOURCE}")
# Each decoder must keep its own AHD matrices and unpacker state while
# a look-ahead decode overlaps with a foreground thumbnail request.
target_compile_definitions(spk_libraw PUBLIC LIBRAW_NODLL)
target_compile_features(spk_libraw PUBLIC cxx_std_11)
set_target_properties(spk_libraw PROPERTIES POSITION_INDEPENDENT_CODE ON)
if(WIN32)
    target_link_libraries(spk_libraw PUBLIC ws2_32)
else()
    target_link_libraries(spk_libraw PUBLIC m)
endif()
# LibRaw's own sources are not ours to warn about.
if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(spk_libraw PRIVATE -w)
endif()
# Select the LGPL-2.1 option offered by the LibRaw dual license.
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/third-party/LibRaw")
foreach(notice LICENSE.LGPL COPYRIGHT)
    configure_file("${SPEKTRALAB_LIBRAW_SOURCE}/${notice}" "third-party/LibRaw/${notice}" COPYONLY)
endforeach()
