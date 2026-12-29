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
/// identifier, or nil when nothing is known. Resolution is exact-first, then
/// the longest known dot-delimited parent identifier (never a bare top-level
/// component such as `com` or `apple`): for example
/// `com.iosaresearch.wqfilebrowser.534NAW8TFA` and
/// `com.tencent.xin.ShareExtension` resolve through their known parents, and
/// `group.`/`systemgroup.` identifiers are first stripped and then resolved the
/// same way. The returned name never contains a "(Group)" suffix; callers add
/// that when appropriate.
NSString * _Nullable WQKnownNameForIdentifier(NSString * _Nullable identifier);

/// Exact-only variant of WQKnownNameForIdentifier: no group stripping and no
/// parent fallback. Callers use this to give an exact built-in match priority
/// over parent-prefix user aliases or LaunchServices names.
NSString * _Nullable WQKnownExactNameForIdentifier(NSString * _Nullable identifier);

/// Built-in search keywords (English and Chinese) for an identifier, including
/// the friendly name, the identifier itself, its last dot component, those of
/// known parent identifiers, and the keywords of group-stripped variants.
/// Returns an empty array when nothing is known. Chinese names are always
/// included as keywords.
NSArray<NSString *> *WQKnownKeywordsForIdentifier(NSString * _Nullable identifier);

/// Every identifier in the built-in table, sorted, for diagnostics and tests.
NSArray<NSString *> *WQKnownIdentifiers(void);

/// Returns the identifier with one leading `group.` or `systemgroup.` prefix
/// removed, or nil when the identifier has no such prefix or nothing follows
/// it. Used by the alias/keyword layer to mirror the group resolution rules.
NSString * _Nullable WQStripGroupIdentifierPrefix(NSString * _Nullable identifier);

NS_ASSUME_NONNULL_END
