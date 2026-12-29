import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:common_ui/common_ui.dart';

void main() {
  testWidgets('segmented cards keep their corner sizes and continuous shape', (
    tester,
  ) async {
    await tester.pumpWidget(
      const AppWindow(
        home: FluxScaffold(
          body: FluxListGroup(
            children: [SizedBox(height: 48), SizedBox(height: 48)],
          ),
        ),
      ),
    );
    final clips = tester
        .widgetList<ClipRSuperellipse>(
          find.descendant(
            of: find.byType(FluxListGroup),
            matching: find.byType(ClipRSuperellipse),
          ),
        )
        .toList();
    expect(clips, hasLength(2));
    final size = tester.getSize(find.byType(ClipRSuperellipse).first);
    final first = clips.first.clipper!.getClip(size);
    final last = clips.last.clipper!.getClip(size);
    expect(first.tlRadiusX, 20);
    expect(first.blRadiusX, 5);
    expect(last.tlRadiusX, 5);
    expect(last.blRadiusX, 20);
  });
}
