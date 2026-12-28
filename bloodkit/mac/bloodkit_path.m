#import <Network/Network.h>
#include <stdatomic.h>
#include "bloodkit_internal.h"

// One process-wide snapshot. Never wait for the first callback on the UI thread.
static _Atomic uint32_t pathFlags = 1u;

uint32_t bk_network_flags(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->is_headless) return 1u;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            static nw_path_monitor_t monitor;
            monitor = nw_path_monitor_create();
            nw_path_monitor_set_queue(monitor, dispatch_queue_create("bloodkit.path", DISPATCH_QUEUE_SERIAL));
            nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
                uint32_t flags = 0;
                if (nw_path_get_status(path) == nw_path_status_satisfied) {
                    flags = 1u;
                    if (nw_path_uses_interface_type(path, nw_interface_type_cellular)) flags |= 2u;
                    if (nw_path_is_expensive(path)) flags |= 4u;
                }
                if (atomic_exchange(&pathFlags, flags) != flags)
                    dispatch_async(dispatch_get_main_queue(), ^{ bk_network_changed(); });
            });
            nw_path_monitor_start(monitor);
        });
    });
    return atomic_load(&pathFlags);
}
