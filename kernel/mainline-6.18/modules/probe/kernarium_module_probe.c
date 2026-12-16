// SPDX-License-Identifier: GPL-2.0-or-later
/* Exercise module code, data and a function-pointer relocation, without hooks. */
#include <linux/compiler.h>
#include <linux/errno.h>
#include <linux/init.h>
#include <linux/module.h>
#include <linux/moduleparam.h>
#include <linux/printk.h>

static int input = 19;
static int result;
module_param(result, int, 0444);
MODULE_PARM_DESC(result, "42 after the module execution self-test succeeds");

static noinline int probe_compute(int value)
{
	return value + 23;
}

static int (*volatile probe_function)(int) = probe_compute;

static int __init probe_init(void)
{
	result = probe_function(READ_ONCE(input));
	if (result != 42)
		return -EINVAL;
	pr_info("kernarium-module-probe: execution self-test passed\n");
	return 0;
}

static void __exit probe_exit(void)
{
	pr_info("kernarium-module-probe: unloaded\n");
}

module_init(probe_init);
module_exit(probe_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Darwin UML module execution probe; not KernelSU");
