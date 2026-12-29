#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Built-in identifier -> display name + search keywords for WQFileBrowser.
//
// The Apple app/service list is adapted from WQFiles' wq_builtin_names()
// (WQLaunchServices.m, Copyright (C) 2026 Taj C (forcequit), GPL-3.0); the
// LaunchServices/AppNames fallback design is inspired by Regitela's AppNames
// helper (ichitaso, GPL-3.0). This file is part of WQFileBrowser (GPL-3.0);
// see LICENSE. Third-party bundle identifiers were cross-checked against App
// Store metadata; a few extra keys are well-known App Group / system-group
// suffixes rather than bundle identifiers.

/// Returns the built-in friendly name for a bundle, group or system-group
/// identifier, or nil when nothing is known. Exact matches win. Identifiers
/// prefixed with `group.` or `systemgroup.` are also resolved through the
/// stripped suffix and through the longest known parent identifier (for
/// example `group.com.tencent.xin.ShareExtension` resolves to WeChat). The
/// returned name never contains a "(Group)" suffix; callers add that when
/// appropriate.
NSString * _Nullable WQKnownNameForIdentifier(NSString * _Nullable identifier);

/// Built-in search keywords (English and Chinese) for an identifier, including
/// the friendly name, the identifier itself, its last dot component, and the
/// keywords of group-stripped / parent variants. Returns an empty array when
/// nothing is known. Chinese names are always included as keywords.
NSArray<NSString *> *WQKnownKeywordsForIdentifier(NSString * _Nullable identifier);

/// Every identifier in the built-in table, sorted, for diagnostics and tests.
NSArray<NSString *> *WQKnownIdentifiers(void);

/// Returns the identifier with one leading `group.` or `systemgroup.` prefix
/// removed, or nil when the identifier has no such prefix or nothing follows
/// it. Used by the alias/keyword layer to mirror the group resolution rules.
NSString * _Nullable WQStripGroupIdentifierPrefix(NSString * _Nullable identifier);

NS_ASSUME_NONNULL_END
