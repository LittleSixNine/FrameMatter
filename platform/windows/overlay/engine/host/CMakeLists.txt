# spektralab-host: the engine as a child process (desktop/HOST-PROTOCOL.md).
add_executable(spektralab-host
    main.cpp
    native_services.cpp
    image_io.cpp
    output.cpp
    platform.cpp
    stb_impl.cpp
    tiff_ifd.cpp
    white_balance.cpp
)
target_compile_features(spektralab-host PRIVATE cxx_std_20)
target_include_directories(spektralab-host PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${CMAKE_CURRENT_SOURCE_DIR}/../include"
    "${CMAKE_CURRENT_SOURCE_DIR}/../src"
    "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/stb")
target_link_libraries(spektralab-host PRIVATE spk_image_io spk_libraw spektralab_engine spektralab_core)
if(DEFINED SPEKTRALAB_HOST_VERSION)
    target_compile_definitions(spektralab-host PRIVATE SPEKTRALAB_HOST_VERSION="${SPEKTRALAB_HOST_VERSION}")
endif()
if(WIN32)
    target_link_libraries(spektralab-host PRIVATE ws2_32 shell32 mscms bcrypt psapi "${FM_METER_DIR}/libfm_meter.dll.a")
endif()
if(SPEKTRALAB_STATIC_RUNTIME AND CMAKE_CXX_COMPILER_ID STREQUAL "GNU")
    target_link_options(spektralab-host PRIVATE -static-libstdc++ -static-libgcc)
    if(MINGW)
        target_link_options(spektralab-host PRIVATE -static)
    endif()
endif()
if(WIN32)
    set(photo "${CMAKE_BINARY_DIR}/../deps/photo/mingw64")
    target_sources(spektralab-host PRIVATE export_metadata.cpp lens.cpp)
    target_include_directories(spektralab-host PRIVATE "${photo}/include")
    target_link_libraries(spektralab-host PRIVATE "${photo}/lib/liblensfun.dll.a" "${photo}/lib/libexiv2.a" "${photo}/lib/libexpat.a" "${photo}/lib/libz.a" psapi)
endif()
