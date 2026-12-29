/// Far above the ids the engine hands out, which count up from one.
int _next = 1 << 30;

/// A pointer id for one synthetic event sequence, never handed out before.
///
/// Every event from a Down to its Up carries the same one. The gesture arena is
/// keyed by it, and a recogniser that won by default holds its entry until it
/// is disposed: a reused id then resolves the arena of a later tap, which
/// asserts while the recogniser unmounts.
int nextSyntheticPointerId() => _next++;
