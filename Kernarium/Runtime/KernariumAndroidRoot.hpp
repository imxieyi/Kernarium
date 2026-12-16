// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once

#include "KernariumRuntime.h"
#include "block/android_boot.hpp"

#include <cstddef>

namespace kernarium::androidroot {

/* A legacy request (including android_root=1) cannot opt in. */
[[nodiscard]] inline bool kernelSU(const kernarium_runtime_boot& boot) noexcept
{
    return boot.struct_size >= offsetof(kernarium_runtime_boot, android_kernelsu) +
               sizeof(boot.android_kernelsu) && boot.android_kernelsu == 1U &&
           boot.android_boot_mode == static_cast<std::uint32_t>(uml::android::BootMode::normal);
}

/* iOS retains signed executable mappings even after a clean power-off.
 * ActiveRuntime serializes every call to admit. Never reuse a window with
 * text from the other kernel, including after a failed first start. */
class ProcessKernel final {
public:
    [[nodiscard]] bool admit(bool kernelSU) noexcept
    {
        if (chosen_ && kernelSU_ != kernelSU)
            return false;
        chosen_ = true;
        kernelSU_ = kernelSU;
        return true;
    }
private:
    bool chosen_ {};
    bool kernelSU_ {};
};

/* What a request states before the word was added to it. */
inline constexpr std::size_t bootSizeBeforeSafeMode =
    offsetof(kernarium_runtime_boot, android_safe_mode);

/* Whether `boot` asks for the safe start: its struct_size covers the word and
 * the word is not zero. An older caller, whose request ends before the word,
 * and one that states zero ask for nothing. */
[[nodiscard]] inline bool safeMode(const kernarium_runtime_boot& boot) noexcept
{
    return boot.struct_size >=
               bootSizeBeforeSafeMode + sizeof(boot.android_safe_mode) &&
           boot.android_safe_mode != 0U;
}

} // namespace kernarium::androidroot
