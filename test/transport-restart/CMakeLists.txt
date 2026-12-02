cmake_minimum_required(VERSION 3.22)
project(QuickDeskTransportRestartTests LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
find_package(Qt6 REQUIRED COMPONENTS Core Gui Quick Multimedia Network Sql Test)
get_filename_component(DEFAULT_QUICKDESK_ROOT "${CMAKE_CURRENT_LIST_DIR}/../.." ABSOLUTE)
set(QUICKDESK_ROOT "${DEFAULT_QUICKDESK_ROOT}" CACHE PATH "QuickDesk repository")
set(CLIENTMANAGER_DIR "${QUICKDESK_ROOT}/QuickDesk/src/manager" CACHE PATH "Candidate ClientManager directory")
set(QD "${QUICKDESK_ROOT}/QuickDesk")
find_package(spdlog CONFIG QUIET)
if(NOT TARGET spdlog::spdlog)
    add_subdirectory("${QD}/3rdparty/spdlog" "${CMAKE_CURRENT_BINARY_DIR}/spdlog")
endif()
add_executable(transport_restart_test
    transport_restart_test.cpp
    "${CLIENTMANAGER_DIR}/ClientManager.cpp"
    "${CLIENTMANAGER_DIR}/ClientManager.h"
    "${QD}/src/manager/NativeMessaging.cpp"
    "${QD}/src/manager/NativeMessaging.h"
    "${QD}/src/manager/FileTransferQueue.cpp"
    "${QD}/src/manager/FileTransferQueue.h"
    "${QD}/src/manager/SharedMemoryManager.cpp"
    "${QD}/src/manager/SharedMemoryManager.h"
    "${QD}/src/component/CursorImageProvider.cpp"
    "${QD}/src/common/ProcessStatus.h"
    "${QD}/src/core/localconfigcenter.cpp"
    "${QD}/src/core/localconfigcenter.h"
    "${QD}/src/core/db/appconfigdatabase.cpp"
    "${QD}/infra/db/dbbase.cpp"
    "${QD}/infra/env/applicationcontext.cpp"
    "${QD}/infra/log/log.cpp"
    "${QD}/base/util.cpp"
)
target_include_directories(transport_restart_test PRIVATE
    "${CLIENTMANAGER_DIR}" "${QD}" "${QD}/src" "${QD}/src/manager")
target_link_libraries(transport_restart_test PRIVATE
    Qt6::Core Qt6::Gui Qt6::Quick Qt6::Multimedia Qt6::Network Qt6::Sql Qt6::Test spdlog::spdlog)
if(MSVC)
    target_compile_options(transport_restart_test PRIVATE /utf-8)
else()
    target_compile_options(transport_restart_test PRIVATE
        -Wall -Wextra -Werror -Wno-deprecated-declarations)
    if(CMAKE_CXX_COMPILER_ID STREQUAL "GNU")
        target_compile_options(transport_restart_test PRIVATE -Wno-dangling-reference)
    endif()
endif()
enable_testing()
add_test(NAME transport_restart_contract COMMAND transport_restart_test)
set_tests_properties(transport_restart_contract PROPERTIES TIMEOUT 30)
