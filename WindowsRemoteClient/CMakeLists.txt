cmake_minimum_required(VERSION 3.16)
project(DynamicHelperRemote LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(WIN32)
    add_executable(DynamicHelperRemote src/main.cpp)
    target_include_directories(DynamicHelperRemote PRIVATE src)
    target_compile_definitions(DynamicHelperRemote PRIVATE UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN)

    if(MSVC)
        target_compile_options(DynamicHelperRemote PRIVATE /W4 /EHsc /utf-8)
        # Static CRT so the resulting .exe runs on any Windows PC without VC++ Redistributable
        set_property(TARGET DynamicHelperRemote PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
    else()
        target_compile_options(DynamicHelperRemote PRIVATE -Wall -Wextra -municode)
        target_link_options(DynamicHelperRemote PRIVATE -municode -static -static-libgcc -static-libstdc++)
    endif()

    target_link_libraries(DynamicHelperRemote PRIVATE ws2_32 iphlpapi advapi32 user32 gdi32 gdiplus shell32 ole32 uuid wtsapi32)
endif()

enable_testing()
add_executable(test_protocol_keymap tests/test_protocol_keymap.cpp)
target_include_directories(test_protocol_keymap PRIVATE src)
if(MSVC)
    target_compile_options(test_protocol_keymap PRIVATE /W4 /EHsc /utf-8)
else()
    target_compile_options(test_protocol_keymap PRIVATE -Wall -Wextra)
endif()
add_test(NAME ProtocolAndKeymapTests COMMAND test_protocol_keymap)
