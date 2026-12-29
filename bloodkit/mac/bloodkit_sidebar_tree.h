// The rows of the native sidebar as a tree, and what a drop between them means. Shared by AppKit's outline view
// (appkit/sidebar.inc) and UIKit's collection view (ios/private/10b_sidebar.inc). Each host includes it once.
#ifndef BLOODKIT_SIDEBAR_TREE_H
#define BLOODKIT_SIDEBAR_TREE_H

#import <Foundation/Foundation.h>
#include "bloodkit_abi.h"

@interface BKSidebarItem : NSObject
@property (nonatomic, assign) uint32_t itemId;
@property (nonatomic, assign) uint32_t parentId;
@property (nonatomic, assign) uint32_t kind;  // BK_MSBL_ITEM_*
@property (nonatomic, assign) uint32_t flags; // BK_MSBL_IFLAG_*
@property (nonatomic, assign) NSUInteger order; // among the app's rows that are not pinned
@property (nonatomic, weak) __kindof BKSidebarItem *parent;
@property (nonatomic, strong) NSMutableArray *children; // of the host's kind of item, as in all lists below
@end
@implementation BKSidebarItem
- (instancetype)init {
    self = [super init];
    if (self) _children = [NSMutableArray array];
    return self;
}
@end

typedef struct {
    uint32_t kind; // BK_MSBL_MOVE_*
    uint32_t target;
    uint32_t index;
} BkSidebarMove;

static inline BOOL bk_sidebar_is_row(BKSidebarItem *n) { return n && (n.kind == BK_MSBL_ITEM_ROW || n.kind == BK_MSBL_ITEM_TAG); }
static inline BOOL bk_sidebar_is_folder(BKSidebarItem *n) { return n && (n.flags & BK_MSBL_IFLAG_FOLDER) != 0u; }
static inline BOOL bk_sidebar_is_pinned(BKSidebarItem *n) { return n && (n.flags & BK_MSBL_IFLAG_PINNED) != 0u; }

/// Puts `items`, in the app's order, under their parents. Rows that are pinned go to `cards` instead when that is given.
static NSMutableArray *bk_sidebar_link(NSArray *items, NSMutableArray *cards) {
    NSMutableDictionary<NSNumber *, BKSidebarItem *> *byId = [NSMutableDictionary dictionaryWithCapacity:items.count];
    NSMutableArray *roots = [NSMutableArray array];
    NSUInteger order = 0u;
    for (BKSidebarItem *n in items) {
        byId[@(n.itemId)] = n;
        [n.children removeAllObjects];
        n.parent = nil;
        if (bk_sidebar_is_row(n)) n.order = bk_sidebar_is_pinned(n) ? 0u : order++;
    }
    for (BKSidebarItem *n in items) {
        if (cards && bk_sidebar_is_row(n) && bk_sidebar_is_pinned(n)) {
            [cards addObject:n];
            continue;
        }
        BKSidebarItem *up = n.parentId != 0u ? byId[@(n.parentId)] : nil;
        // The app has no circles in its rows. One would hang the loops below, so it is cut here
        for (BKSidebarItem *a = up; a; a = a.parent) if (a == n) { up = nil; break; }
        if (up && up != n && (up.kind == BK_MSBL_ITEM_SECTION || bk_sidebar_is_folder(up)) && !(cards && bk_sidebar_is_row(up) && bk_sidebar_is_pinned(up))) {
            n.parent = up;
            [up.children addObject:n];
        } else {
            [roots addObject:n];
        }
    }
    return roots;
}

/// The rows of `list` and everything in them, without headings.
static NSUInteger bk_sidebar_count_rows(NSArray *list) {
    NSUInteger n = 0u;
    for (BKSidebarItem *i in list) n += (bk_sidebar_is_row(i) ? 1u : 0u) + bk_sidebar_count_rows(i.children);
    return n;
}

static void bk_sidebar_last_order(BKSidebarItem *n, NSUInteger *past) {
    if (bk_sidebar_is_row(n) && !bk_sidebar_is_pinned(n)) *past = MAX(*past, n.order + 1u);
    for (BKSidebarItem *c in n.children) bk_sidebar_last_order(c, past);
}

static BOOL bk_sidebar_first_order(NSArray *list, NSUInteger *at) {
    for (BKSidebarItem *n in list) {
        if (bk_sidebar_is_row(n) && !bk_sidebar_is_pinned(n)) { *at = n.order; return YES; }
        if (bk_sidebar_first_order(n.children, at)) return YES;
    }
    return NO;
}

/// What it means to drop `dragged` at `index` of `parent`'s children, or of `roots` without a parent. `dragged` is not in
/// the tree while it is dragged.
static BkSidebarMove bk_sidebar_move_to(BKSidebarItem *dragged, NSArray *roots, BKSidebarItem *parent, NSUInteger index) {
    BkSidebarMove m = {BK_MSBL_MOVE_NONE, 0u, 0u};
    NSArray<BKSidebarItem *> *list = parent ? parent.children : roots;
    if (index > list.count) index = list.count;
    if (parent.kind == BK_MSBL_ITEM_SECTION && bk_sidebar_is_pinned(parent)) return (BkSidebarMove){BK_MSBL_MOVE_PIN, 0u, (uint32_t)index};
    BKSidebarItem *next = index < list.count ? list[index] : nil, *prev = index > 0u ? list[index - 1u] : nil;
    if (!bk_sidebar_is_row(next)) next = nil;
    if (!bk_sidebar_is_row(prev)) prev = nil;
    if (bk_sidebar_is_pinned(dragged) && !bk_sidebar_is_folder(parent)) {
        NSUInteger at = 0u;
        if (next) {
            at = next.order;
        } else if (prev) {
            bk_sidebar_last_order(prev, &at);
        } else {
            // A heading without rows: before the first row below it
            NSUInteger top = parent ? [roots indexOfObjectIdenticalTo:parent] : index;
            NSArray *below = top != NSNotFound && top < roots.count ? [roots subarrayWithRange:NSMakeRange(top, roots.count - top)] : @[];
            if (!bk_sidebar_first_order(below, &at)) for (BKSidebarItem *r in roots) bk_sidebar_last_order(r, &at);
        }
        return (BkSidebarMove){BK_MSBL_MOVE_UNPIN, 0u, (uint32_t)at};
    }
    if (next) return (BkSidebarMove){BK_MSBL_MOVE_BEFORE, next.itemId, 0u};
    if (prev) return (BkSidebarMove){BK_MSBL_MOVE_AFTER, prev.itemId, 0u};
    if (bk_sidebar_is_folder(parent)) return (BkSidebarMove){BK_MSBL_MOVE_INTO, parent.itemId, 0u};
    return m;
}

/// Whether `dragged` can be dropped on `on`.
static BOOL bk_sidebar_can_nest(BKSidebarItem *dragged, BKSidebarItem *on) {
    if (!dragged || !bk_sidebar_is_row(on) || (on.flags & BK_MSBL_IFLAG_NESTS) == 0u || (on.flags & BK_MSBL_IFLAG_DISABLED) != 0u) return NO;
    if (dragged.parentId == on.itemId && bk_sidebar_is_folder(on)) return NO; // it is in there already
    for (BKSidebarItem *a = on; a; a = a.parent) if (a == dragged) return NO;
    return YES;
}

#endif
