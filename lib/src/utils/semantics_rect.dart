import 'dart:ui' show FlutterView;

import 'package:flutter/rendering.dart';

/// [node]'s rect in global logical pixels, the space pointer events use.
///
/// A [SemanticsNode.rect] is local to the node; each transform up to the
/// root maps it onto the parent, the way `globalRectFromSemantics` in
/// `ext_find.dart` composes them. The root's transform folds in [view]'s
/// device pixel ratio, so the composed rect is physical and is divided back.
Rect globalRectOfNode(SemanticsNode node, FlutterView view) {
  Rect rect = node.rect;
  for (
    SemanticsNode? current = node;
    current != null;
    current = current.parent
  ) {
    final Matrix4? transform = current.transform;
    if (transform != null) {
      rect = MatrixUtils.transformRect(transform, rect);
    }
  }
  final double dpr = view.devicePixelRatio;
  return Rect.fromLTRB(
    rect.left / dpr,
    rect.top / dpr,
    rect.right / dpr,
    rect.bottom / dpr,
  );
}
