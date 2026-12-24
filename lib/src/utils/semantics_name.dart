/// What a semantics node is called, and the on/off state it shows. One place,
/// so the line a snapshot prints and the name a selector accepts cannot drift.
library;

import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/rendering.dart';

/// The name [node] is searched and counted under: its own label, or its own
/// tooltip when neither it nor the merge boundary that prints it has a label.
///
/// Own strings only, never the merged ones: a boundary's merged label is
/// counted on the descendant that owns it (see the walk in `ext_observe.dart`).
/// The boundary check keeps a tooltip that a labelled line never shows out of
/// reach.
String ownSemanticsName(SemanticsNode node) {
  if (node.label.isNotEmpty || node.tooltip.isEmpty) return node.label;

  SemanticsNode boundary = node;
  while (boundary.isMergedIntoParent && boundary.parent != null) {
    boundary = boundary.parent!;
  }
  return boundary.getSemanticsData().label.isEmpty ? node.tooltip : '';
}

/// The name [data] prints under: its merged label, or its merged tooltip when
/// it has none.
String mergedSemanticsName(SemanticsData data) =>
    data.label.isNotEmpty ? data.label : data.tooltip;

/// `checked`, `unchecked` or `mixed` for a checked flag, `on` or `off` for a
/// toggled one; null for a node with neither.
String? semanticsState(SemanticsData data) {
  final SemanticsFlags flags = data.flagsCollection;
  if (flags.isChecked != CheckedState.none) {
    return switch (flags.isChecked) {
      CheckedState.isTrue => 'checked',
      CheckedState.mixed => 'mixed',
      _ => 'unchecked',
    };
  }
  if (flags.isToggled == Tristate.none) return null;
  return flags.isToggled == Tristate.isTrue ? 'on' : 'off';
}
