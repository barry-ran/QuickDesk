cmake_minimum_required(VERSION 3.22)
project(QuickDeskAccessTests LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_AUTOMOC ON)
find_package(Qt6 REQUIRED COMPONENTS Core Test Network Concurrent)
add_executable(access_test access_test.cpp
    ../../QuickDesk/src/manager/AccessVault.cpp
    ../../QuickDesk/src/manager/AccessManager.cpp
    ../../QuickDesk/src/manager/AccessManager.h)
target_include_directories(access_test PRIVATE ../../QuickDesk/src/manager)
target_link_libraries(access_test PRIVATE Qt6::Core Qt6::Test Qt6::Network Qt6::Concurrent)
if(WIN32)
    target_link_libraries(access_test PRIVATE advapi32)
    target_compile_options(access_test PRIVATE /utf-8)
elseif(APPLE)
    target_link_libraries(access_test PRIVATE "-framework Security" "-framework CoreFoundation")
endif()
enable_testing()
add_test(NAME access_policy COMMAND access_test)
if(WIN32)
    set_tests_properties(access_policy PROPERTIES
        ENVIRONMENT_MODIFICATION "PATH=path_list_prepend:$<TARGET_FILE_DIR:Qt6::Core>")
endif()
