// SPDX-License-Identifier: GPL-2.0-or-later

#include "KernariumAndroidRoot.hpp"
#include "named_tests.hpp"
#include "require.hpp"

#include <cstddef>
#include <cstdint>

namespace {

using namespace kernarium::androidroot;
using uml::testing::require;

kernarium_runtime_boot request(std::uint32_t choice)
{
    kernarium_runtime_boot boot {};
    boot.struct_size = static_cast<std::uint32_t>(sizeof(boot));
    boot.android_boot_mode = static_cast<std::uint32_t>(uml::android::BootMode::normal);
    boot.android_kernelsu = choice;
    return boot;
}

void stockIsTheDefaultAndLegacyRootIsIgnored()
{
    require(!kernelSU(request(0U)));
    auto boot = request(0U);
    boot.android_root = 1U;
    require(!kernelSU(boot));
    require(!kernelSU(kernarium_runtime_boot {}));
}

void onlyExplicitNormalBootSelectsKernelSU()
{
    require(kernelSU(request(1U)));
    require(!kernelSU(request(2U)));
    require(!kernelSU(request(0xffffffffU)));
    auto boot = request(1U);
    boot.android_boot_mode = static_cast<std::uint32_t>(uml::android::BootMode::recovery);
    require(!kernelSU(boot));
    boot.android_boot_mode = static_cast<std::uint32_t>(uml::android::BootMode::automatic);
    require(!kernelSU(boot));
}

void olderAndTruncatedRequestsStayOnStock()
{
    auto boot = request(1U);
    boot.android_root = 1U;
    constexpr auto offset = offsetof(kernarium_runtime_boot, android_kernelsu);
    constexpr auto oldEnd = offsetof(kernarium_runtime_boot, data_layout) + sizeof(std::uint32_t);
    constexpr auto oldSize = (oldEnd + alignof(kernarium_runtime_boot) - 1U) &
                             ~(alignof(kernarium_runtime_boot) - 1U);
    static_assert(offset == oldSize);
    boot.struct_size = static_cast<std::uint32_t>(oldSize);
    boot.reserved_api65 = 1U;
    require(!kernelSU(boot));
    static_assert(KERNARIUM_RUNTIME_API_VERSION >= 66U);
    for (std::size_t i = 0; i < sizeof(boot.android_kernelsu); ++i) {
        boot.struct_size = static_cast<std::uint32_t>(offset + i);
        require(!kernelSU(boot));
    }
    boot.struct_size = static_cast<std::uint32_t>(offset + sizeof(boot.android_kernelsu));
    require(kernelSU(boot));
}

void switchingEitherWayRequiresANewProcess()
{
    ProcessKernel first;
    require(first.admit(false));
    require(first.admit(false));
    require(!first.admit(true));
    require(first.admit(false));
    ProcessKernel second;
    require(second.admit(true));
    require(!second.admit(false));
    require(second.admit(true));
}

/* A request of the current layout that states `safe`. */
kernarium_runtime_boot safeRequest(std::uint32_t safe)
{
    kernarium_runtime_boot boot {};
    boot.struct_size = static_cast<std::uint32_t>(sizeof(boot));
    boot.android_safe_mode = safe;
    return boot;
}

void aRequestThatStatesNothingStartsNormally()
{
    require(!safeMode(safeRequest(0U)));
    kernarium_runtime_boot zeroed {};
    zeroed.struct_size = static_cast<std::uint32_t>(sizeof(zeroed));
    require(!safeMode(zeroed));
    /* The word is its own: the root word does not ask for the safe start. */
    require(!safeMode(request(1U)));
    require(!kernelSU(safeRequest(1U)));
}

void anyNonzeroSafeWordAsksForTheSafeStart()
{
    require(safeMode(safeRequest(1U)));
    require(safeMode(safeRequest(2U)));
    require(safeMode(safeRequest(0xffffffffU)));
}

void aRequestThatEndsBeforeTheSafeWordNeverStatesIt()
{
    /* A request of API 46 ends at the word: whatever the bytes past its
     * struct_size hold is not its own. */
    kernarium_runtime_boot boot = safeRequest(1U);
    boot.struct_size = static_cast<std::uint32_t>(bootSizeBeforeSafeMode);
    require(!safeMode(boot));
    boot.struct_size = static_cast<std::uint32_t>(
        bootSizeBeforeSafeMode + sizeof(boot.android_safe_mode) - 1U);
    require(!safeMode(boot));
    boot.struct_size = static_cast<std::uint32_t>(
        bootSizeBeforeSafeMode + sizeof(boot.android_safe_mode));
    require(safeMode(boot));
}

void theSafeWordIsFollowedOnlyByTheDisplayEdgesPointerAndTheApiIsTheOneThatAddedIt()
{
    /* Nothing but the display edges pointer (runtime API 53, in its own test)
     * may follow the safe word unnoticed. */
    require(bootSizeBeforeSafeMode + sizeof(std::uint32_t) <=
            sizeof(kernarium_runtime_boot));
    require(offsetof(kernarium_runtime_boot, android_display_edges) >=
            bootSizeBeforeSafeMode + sizeof(std::uint32_t));
    require(offsetof(kernarium_runtime_boot, android_display_edges) -
                bootSizeBeforeSafeMode <=
            sizeof(void*));
    require(KERNARIUM_RUNTIME_API_VERSION >= 47U);
}

} // namespace

int main()
{
    static constexpr uml::testing::NamedTest tests[] = {
        {"stock-is-the-default-and-legacy-root-is-ignored", stockIsTheDefaultAndLegacyRootIsIgnored},
        {"only-explicit-normal-boot-selects-kernelsu", onlyExplicitNormalBootSelectsKernelSU},
        {"older-and-truncated-requests-stay-on-stock", olderAndTruncatedRequestsStayOnStock},
        {"switching-either-way-requires-a-new-process", switchingEitherWayRequiresANewProcess},
        {"a-request-that-states-nothing-starts-normally",
         aRequestThatStatesNothingStartsNormally},
        {"any-nonzero-safe-word-asks-for-the-safe-start",
         anyNonzeroSafeWordAsksForTheSafeStart},
        {"a-request-that-ends-before-the-safe-word-never-states-it",
         aRequestThatEndsBeforeTheSafeWordNeverStatesIt},
        {"the-safe-word-is-followed-only-by-the-display-edges-pointer-and-the-api-is-the-one-that-added-it",
         theSafeWordIsFollowedOnlyByTheDisplayEdgesPointerAndTheApiIsTheOneThatAddedIt},
    };
    return uml::testing::runNamedTests(tests);
}
