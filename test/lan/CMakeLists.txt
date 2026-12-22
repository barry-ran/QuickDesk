cmake_minimum_required(VERSION 3.22)
project(QuickDeskLanTests LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
find_package(Qt6 REQUIRED COMPONENTS Core Network WebSockets Test Concurrent)
enable_testing()
add_executable(lan_signal_test
    lan_signal_test.cpp
    ../../QuickDesk/src/manager/LanSignalNode.h
    ../../QuickDesk/src/manager/LanSignalNode.cpp
    ../../QuickDesk/src/manager/LanPairing.cpp
    ../../QuickDesk/src/manager/LanPairing.h
)
target_include_directories(lan_signal_test PRIVATE ../../QuickDesk/src/manager)
target_compile_definitions(lan_signal_test PRIVATE QUICKDESK_LAN_TEST_APPROVAL_MS=3500)
target_link_libraries(lan_signal_test PRIVATE Qt6::Core Qt6::Network Qt6::WebSockets Qt6::Test Qt6::Concurrent)
add_test(NAME lan_verified_handoff COMMAND lan_signal_test verifiedHandoffState)
add_test(NAME lan_signal_loopback COMMAND lan_signal_test)
set_tests_properties(lan_signal_loopback PROPERTIES TIMEOUT 45)
if(WIN32)
    target_link_libraries(lan_signal_test PRIVATE bcrypt)
    set_tests_properties(lan_signal_loopback lan_verified_handoff PROPERTIES
        ENVIRONMENT_MODIFICATION "PATH=path_list_prepend:$<TARGET_FILE_DIR:Qt6::Core>")
elseif(APPLE)
    target_link_libraries(lan_signal_test PRIVATE "-framework Security" "-framework CoreFoundation")
endif()
