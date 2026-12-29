#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns a human-readable name for a bundle identifier, group identifier or
/// system-group identifier. Prefers a user alias, then the LaunchServices name,
/// then a built-in Apple/common-app table. A `group.`/`systemgroup.` identifier
/// resolves through its stripped suffix and is returned as "<Name> (Group)"
/// unless the exact group identifier has a user alias, in which case the alias
/// is returned verbatim. Other identifiers also fall back to their longest
/// known dot-delimited parent, so extension and iLoader instance ids (e.g.
/// `com.tencent.xin.ShareExtension`,
/// `com.iosaresearch.wqfilebrowser.534NAW8TFA`) resolve through their app;
/// bare top-level components are never matched. Never returns the raw
/// identifier or a UUID; returns nil when nothing is known.
NSString * _Nullable WQDisplayNameForIdentifier(NSString * _Nullable identifier);

/// Human-readable label for a specific container path. The path is canonicalized
/// (WQCanonicalPath); an exact path-specific user alias overrides an identifier
/// alias, which itself prefers a user alias over LaunchServices and the built-in
/// table. When identifier is nil/empty it is read from the container xattrs
/// (WQContainerIdentifierForPath). Returns nil when nothing is known.
NSString * _Nullable WQDisplayNameForPath(NSString *path, NSString * _Nullable identifier);

/// Search keywords for a container: title, identifier, path, built-in aliases
/// (English and Chinese), group-stripped identifier variants, and any user
/// aliases that apply. Always includes the identifier and path when available,
/// so unknown containers remain searchable.
NSArray<NSString *> *WQSearchKeywordsForContainer(NSString *path, NSString * _Nullable identifier);

/// User-defined aliases keyed by identifier or canonical full container path
/// (path-like keys are canonicalized on write). Stored in
/// Documents/container-aliases.json. WQSetUserAliases merges by default; pass
/// replace=YES to overwrite the whole table. An empty value removes a key.
NSDictionary<NSString *, NSString *> *WQUserAliases(void);
BOOL WQSetUserAliases(NSDictionary<NSString *, NSString *> *aliases,
                      BOOL replace,
                      NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
