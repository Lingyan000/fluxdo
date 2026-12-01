// Copyright 2013 The Flutter Authors
//
// Redistribution and use in source and binary forms, with or without modification,
// are permitted provided that the following conditions are met:
//
//     * Redistributions of source code must retain the above copyright
//       notice, this list of conditions and the following disclaimer.
//     * Redistributions in binary form must reproduce the above
//       copyright notice, this list of conditions and the following
//       disclaimer in the documentation and/or other materials provided
//       with the distribution.
//     * Neither the name of Google Inc. nor the names of its
//       contributors may be used to endorse or promote products derived
//       from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
// ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR
// ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
// ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
// SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

part of 'metaverse_widget_library.dart';

/// 从 rfw 核心组件中保留的布局、文本和手势实现。图片由宿主按插件权限获取。
///
/// 不调用 `rfw` 的 `createCoreWidgets()`，避免其内部未放行的 `Icon` 组件
/// 拉入 `ArgumentDecoders.iconData()` 的非 `const` [IconData] 构造，导致
/// Flutter release 构建无法执行 `--tree-shake-icons`。
Map<String, LocalWidgetBuilder> _coreWidgetsDefinitions() =>
    <String, LocalWidgetBuilder>{
      'Align': (BuildContext context, DataSource source) {
        return AnimatedAlign(
          duration: ArgumentDecoders.duration(source, ['duration'], context),
          curve: ArgumentDecoders.curve(source, ['curve'], context),
          alignment:
              ArgumentDecoders.alignment(source, ['alignment']) ??
              Alignment.center,
          widthFactor: source.v<double>(['widthFactor']),
          heightFactor: source.v<double>(['heightFactor']),
          onEnd: source.voidHandler(['onEnd']),
          child: source.optionalChild(['child']),
        );
      },

      'AspectRatio': (BuildContext context, DataSource source) {
        return AspectRatio(
          aspectRatio: source.v<double>(['aspectRatio']) ?? 1.0,
          child: source.optionalChild(['child']),
        );
      },

      'Center': (BuildContext context, DataSource source) {
        return Center(
          widthFactor: source.v<double>(['widthFactor']),
          heightFactor: source.v<double>(['heightFactor']),
          child: source.optionalChild(['child']),
        );
      },

      'ClipRRect': (BuildContext context, DataSource source) {
        return ClipRRect(
          borderRadius:
              ArgumentDecoders.borderRadius(source, ['borderRadius']) ??
              BorderRadius.zero,
          clipBehavior:
              ArgumentDecoders.enumValue<Clip>(Clip.values, source, [
                'clipBehavior',
              ]) ??
              Clip.antiAlias,
          child: source.optionalChild(['child']),
        );
      },

      'ColoredBox': (BuildContext context, DataSource source) {
        return ColoredBox(
          color:
              ArgumentDecoders.color(source, ['color']) ??
              const Color(0xFF000000),
          child: source.optionalChild(['child']),
        );
      },

      'Column': (BuildContext context, DataSource source) {
        return Column(
          mainAxisAlignment:
              ArgumentDecoders.enumValue<MainAxisAlignment>(
                MainAxisAlignment.values,
                source,
                ['mainAxisAlignment'],
              ) ??
              MainAxisAlignment.start,
          mainAxisSize:
              ArgumentDecoders.enumValue<MainAxisSize>(
                MainAxisSize.values,
                source,
                ['mainAxisSize'],
              ) ??
              MainAxisSize.max,
          crossAxisAlignment:
              ArgumentDecoders.enumValue<CrossAxisAlignment>(
                CrossAxisAlignment.values,
                source,
                ['crossAxisAlignment'],
              ) ??
              CrossAxisAlignment.center,
          textDirection: ArgumentDecoders.enumValue<TextDirection>(
            TextDirection.values,
            source,
            ['textDirection'],
          ),
          verticalDirection:
              ArgumentDecoders.enumValue<VerticalDirection>(
                VerticalDirection.values,
                source,
                ['verticalDirection'],
              ) ??
              VerticalDirection.down,
          textBaseline: ArgumentDecoders.enumValue<TextBaseline>(
            TextBaseline.values,
            source,
            ['textBaseline'],
          ),
          children: source.childList(['children']),
        );
      },

      'DefaultTextStyle': (BuildContext context, DataSource source) {
        return AnimatedDefaultTextStyle(
          duration: ArgumentDecoders.duration(source, ['duration'], context),
          curve: ArgumentDecoders.curve(source, ['curve'], context),
          style:
              ArgumentDecoders.textStyle(source, ['style']) ??
              const TextStyle(),
          textAlign: ArgumentDecoders.enumValue<TextAlign>(
            TextAlign.values,
            source,
            ['textAlign'],
          ),
          softWrap: source.v<bool>(['softWrap']) ?? true,
          overflow:
              ArgumentDecoders.enumValue<TextOverflow>(
                TextOverflow.values,
                source,
                ['overflow'],
              ) ??
              TextOverflow.clip,
          maxLines: source.v<int>(['maxLines']),
          textWidthBasis:
              ArgumentDecoders.enumValue<TextWidthBasis>(
                TextWidthBasis.values,
                source,
                ['textWidthBasis'],
              ) ??
              TextWidthBasis.parent,
          textHeightBehavior: ArgumentDecoders.textHeightBehavior(source, [
            'textHeightBehavior',
          ]),
          onEnd: source.voidHandler(['onEnd']),
          child: source.child(['child']),
        );
      },

      'Directionality': (BuildContext context, DataSource source) {
        return Directionality(
          textDirection:
              ArgumentDecoders.enumValue<TextDirection>(
                TextDirection.values,
                source,
                ['textDirection'],
              ) ??
              TextDirection.ltr,
          child: source.child(['child']),
        );
      },

      'Expanded': (BuildContext context, DataSource source) {
        return Expanded(
          flex: source.v<int>(['flex']) ?? 1,
          child: source.child(['child']),
        );
      },

      'Flexible': (BuildContext context, DataSource source) {
        return Flexible(
          flex: source.v<int>(['flex']) ?? 1,
          fit:
              ArgumentDecoders.enumValue<FlexFit>(FlexFit.values, source, [
                'fit',
              ]) ??
              FlexFit.loose,
          child: source.child(['child']),
        );
      },

      'FittedBox': (BuildContext context, DataSource source) {
        return FittedBox(
          fit:
              ArgumentDecoders.enumValue<BoxFit>(BoxFit.values, source, [
                'fit',
              ]) ??
              BoxFit.contain,
          alignment:
              ArgumentDecoders.alignment(source, ['alignment']) ??
              Alignment.center,
          clipBehavior:
              ArgumentDecoders.enumValue<Clip>(Clip.values, source, [
                'clipBehavior',
              ]) ??
              Clip.none,
          child: source.optionalChild(['child']),
        );
      },

      'FractionallySizedBox': (BuildContext context, DataSource source) {
        return FractionallySizedBox(
          alignment:
              ArgumentDecoders.alignment(source, ['alignment']) ??
              Alignment.center,
          widthFactor: source.v<double>(['widthFactor']),
          heightFactor: source.v<double>(['heightFactor']),
          child: source.child(['child']),
        );
      },

      'GestureDetector': (BuildContext context, DataSource source) {
        return GestureDetector(
          onTap: source.voidHandler(['onTap']),
          onTapDown: source.handler(
            ['onTapDown'],
            (VoidCallback trigger) => (TapDownDetails details) => trigger(),
          ),
          onTapUp: source.handler(
            ['onTapUp'],
            (VoidCallback trigger) => (TapUpDetails details) => trigger(),
          ),
          onTapCancel: source.voidHandler(['onTapCancel']),
          onDoubleTap: source.voidHandler(['onDoubleTap']),
          onLongPress: source.voidHandler(['onLongPress']),
          behavior: ArgumentDecoders.enumValue<HitTestBehavior>(
            HitTestBehavior.values,
            source,
            ['behavior'],
          ),
          child: source.optionalChild(['child']),
        );
      },

      'GridView': (BuildContext context, DataSource source) {
        return GridView.builder(
          scrollDirection:
              ArgumentDecoders.enumValue<Axis>(Axis.values, source, [
                'scrollDirection',
              ]) ??
              Axis.vertical,
          reverse: source.v<bool>(['reverse']) ?? false,
          primary: source.v<bool>(['primary']),
          shrinkWrap: source.v<bool>(['shrinkWrap']) ?? false,
          padding: ArgumentDecoders.edgeInsets(source, ['padding']),
          gridDelegate:
              ArgumentDecoders.gridDelegate(source, ['gridDelegate']) ??
              const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
              ),
          itemBuilder: (BuildContext context, int index) =>
              source.child(['children', index]),
          itemCount: source.length(['children']),
          addAutomaticKeepAlives:
              source.v<bool>(['addAutomaticKeepAlives']) ?? true,
          addRepaintBoundaries:
              source.v<bool>(['addRepaintBoundaries']) ?? true,
          addSemanticIndexes: source.v<bool>(['addSemanticIndexes']) ?? true,
          // ignore: deprecated_member_use
          cacheExtent: source.v<double>(['cacheExtent']),
          semanticChildCount: source.v<int>(['semanticChildCount']),
          dragStartBehavior:
              ArgumentDecoders.enumValue<DragStartBehavior>(
                DragStartBehavior.values,
                source,
                ['dragStartBehavior'],
              ) ??
              DragStartBehavior.start,
          keyboardDismissBehavior:
              ArgumentDecoders.enumValue<ScrollViewKeyboardDismissBehavior>(
                ScrollViewKeyboardDismissBehavior.values,
                source,
                ['keyboardDismissBehavior'],
              ) ??
              ScrollViewKeyboardDismissBehavior.manual,
          restorationId: source.v<String>(['restorationId']),
          clipBehavior:
              ArgumentDecoders.enumValue<Clip>(Clip.values, source, [
                'clipBehavior',
              ]) ??
              Clip.hardEdge,
        );
      },

      'IntrinsicHeight': (BuildContext context, DataSource source) {
        return IntrinsicHeight(child: source.optionalChild(['child']));
      },

      'IntrinsicWidth': (BuildContext context, DataSource source) {
        return IntrinsicWidth(
          stepWidth: source.v<double>(['width']),
          stepHeight: source.v<double>(['height']),
          child: source.optionalChild(['child']),
        );
      },

      'ListBody': (BuildContext context, DataSource source) {
        return ListBody(
          mainAxis:
              ArgumentDecoders.enumValue<Axis>(Axis.values, source, [
                'mainAxis',
              ]) ??
              Axis.vertical,
          reverse: source.v<bool>(['reverse']) ?? false,
          children: source.childList(['children']),
        );
      },

      'ListView': (BuildContext context, DataSource source) {
        return ListView.builder(
          scrollDirection:
              ArgumentDecoders.enumValue<Axis>(Axis.values, source, [
                'scrollDirection',
              ]) ??
              Axis.vertical,
          reverse: source.v<bool>(['reverse']) ?? false,
          primary: source.v<bool>(['primary']),
          shrinkWrap: source.v<bool>(['shrinkWrap']) ?? false,
          padding: ArgumentDecoders.edgeInsets(source, ['padding']),
          itemExtent: source.v<double>(['itemExtent']),
          prototypeItem: source.optionalChild(['prototypeItem']),
          itemCount: source.length(['children']),
          itemBuilder: (BuildContext context, int index) =>
              source.child(['children', index]),
          clipBehavior:
              ArgumentDecoders.enumValue<Clip>(Clip.values, source, [
                'clipBehavior',
              ]) ??
              Clip.hardEdge,
          addAutomaticKeepAlives:
              source.v<bool>(['addAutomaticKeepAlives']) ?? true,
          addRepaintBoundaries:
              source.v<bool>(['addRepaintBoundaries']) ?? true,
          addSemanticIndexes: source.v<bool>(['addSemanticIndexes']) ?? true,
          // ignore: deprecated_member_use
          cacheExtent: source.v<double>(['cacheExtent']),
          semanticChildCount: source.v<int>(['semanticChildCount']),
          dragStartBehavior:
              ArgumentDecoders.enumValue<DragStartBehavior>(
                DragStartBehavior.values,
                source,
                ['dragStartBehavior'],
              ) ??
              DragStartBehavior.start,
          keyboardDismissBehavior:
              ArgumentDecoders.enumValue<ScrollViewKeyboardDismissBehavior>(
                ScrollViewKeyboardDismissBehavior.values,
                source,
                ['keyboardDismissBehavior'],
              ) ??
              ScrollViewKeyboardDismissBehavior.manual,
          restorationId: source.v<String>(['restorationId']),
        );
      },

      'Opacity': (BuildContext context, DataSource source) {
        return AnimatedOpacity(
          duration: ArgumentDecoders.duration(source, ['duration'], context),
          curve: ArgumentDecoders.curve(source, ['curve'], context),
          opacity: source.v<double>(['opacity']) ?? 0.0,
          onEnd: source.voidHandler(['onEnd']),
          alwaysIncludeSemantics:
              source.v<bool>(['alwaysIncludeSemantics']) ?? true,
          child: source.optionalChild(['child']),
        );
      },

      'Padding': (BuildContext context, DataSource source) {
        return AnimatedPadding(
          duration: ArgumentDecoders.duration(source, ['duration'], context),
          curve: ArgumentDecoders.curve(source, ['curve'], context),
          padding:
              ArgumentDecoders.edgeInsets(source, ['padding']) ??
              EdgeInsets.zero,
          onEnd: source.voidHandler(['onEnd']),
          child: source.optionalChild(['child']),
        );
      },

      'Positioned': (BuildContext context, DataSource source) {
        return AnimatedPositionedDirectional(
          duration: ArgumentDecoders.duration(source, ['duration'], context),
          curve: ArgumentDecoders.curve(source, ['curve'], context),
          start: source.v<double>(['start']),
          top: source.v<double>(['top']),
          end: source.v<double>(['end']),
          bottom: source.v<double>(['bottom']),
          width: source.v<double>(['width']),
          height: source.v<double>(['height']),
          onEnd: source.voidHandler(['onEnd']),
          child: source.child(['child']),
        );
      },

      'Rotation': (BuildContext context, DataSource source) {
        return AnimatedRotation(
          duration: ArgumentDecoders.duration(source, ['duration'], context),
          curve: ArgumentDecoders.curve(source, ['curve'], context),
          turns: source.v<double>(['turns']) ?? 0.0,
          alignment:
              (ArgumentDecoders.alignment(source, ['alignment']) ??
                      Alignment.center)
                  .resolve(Directionality.of(context)),
          filterQuality: ArgumentDecoders.enumValue<FilterQuality>(
            FilterQuality.values,
            source,
            ['filterQuality'],
          ),
          onEnd: source.voidHandler(['onEnd']),
          child: source.optionalChild(['child']),
        );
      },

      'Row': (BuildContext context, DataSource source) {
        return Row(
          mainAxisAlignment:
              ArgumentDecoders.enumValue<MainAxisAlignment>(
                MainAxisAlignment.values,
                source,
                ['mainAxisAlignment'],
              ) ??
              MainAxisAlignment.start,
          mainAxisSize:
              ArgumentDecoders.enumValue<MainAxisSize>(
                MainAxisSize.values,
                source,
                ['mainAxisSize'],
              ) ??
              MainAxisSize.max,
          crossAxisAlignment:
              ArgumentDecoders.enumValue<CrossAxisAlignment>(
                CrossAxisAlignment.values,
                source,
                ['crossAxisAlignment'],
              ) ??
              CrossAxisAlignment.center,
          textDirection: ArgumentDecoders.enumValue<TextDirection>(
            TextDirection.values,
            source,
            ['textDirection'],
          ),
          verticalDirection:
              ArgumentDecoders.enumValue<VerticalDirection>(
                VerticalDirection.values,
                source,
                ['verticalDirection'],
              ) ??
              VerticalDirection.down,
          textBaseline: ArgumentDecoders.enumValue<TextBaseline>(
            TextBaseline.values,
            source,
            ['textBaseline'],
          ),
          children: source.childList(['children']),
        );
      },

      'SafeArea': (BuildContext context, DataSource source) {
        return SafeArea(
          left: source.v<bool>(['left']) ?? true,
          top: source.v<bool>(['top']) ?? true,
          right: source.v<bool>(['right']) ?? true,
          bottom: source.v<bool>(['bottom']) ?? true,
          minimum:
              (ArgumentDecoders.edgeInsets(source, ['minimum']) ??
                      EdgeInsets.zero)
                  .resolve(Directionality.of(context)),
          maintainBottomViewPadding:
              source.v<bool>(['maintainBottomViewPadding']) ?? false,
          child: source.child(['child']),
        );
      },

      'Scale': (BuildContext context, DataSource source) {
        return AnimatedScale(
          duration: ArgumentDecoders.duration(source, ['duration'], context),
          curve: ArgumentDecoders.curve(source, ['curve'], context),
          scale: source.v<double>(['scale']) ?? 1.0,
          alignment:
              (ArgumentDecoders.alignment(source, ['alignment']) ??
                      Alignment.center)
                  .resolve(Directionality.of(context)),
          filterQuality: ArgumentDecoders.enumValue<FilterQuality>(
            FilterQuality.values,
            source,
            ['filterQuality'],
          ),
          onEnd: source.voidHandler(['onEnd']),
          child: source.optionalChild(['child']),
        );
      },

      'SingleChildScrollView': (BuildContext context, DataSource source) {
        return SingleChildScrollView(
          scrollDirection:
              ArgumentDecoders.enumValue<Axis>(Axis.values, source, [
                'scrollDirection',
              ]) ??
              Axis.vertical,
          reverse: source.v<bool>(['reverse']) ?? false,
          padding: ArgumentDecoders.edgeInsets(source, ['padding']),
          primary: source.v<bool>(['primary']) ?? true,
          dragStartBehavior:
              ArgumentDecoders.enumValue<DragStartBehavior>(
                DragStartBehavior.values,
                source,
                ['dragStartBehavior'],
              ) ??
              DragStartBehavior.start,
          clipBehavior:
              ArgumentDecoders.enumValue<Clip>(Clip.values, source, [
                'clipBehavior',
              ]) ??
              Clip.hardEdge,
          restorationId: source.v<String>(['restorationId']),
          keyboardDismissBehavior:
              ArgumentDecoders.enumValue<ScrollViewKeyboardDismissBehavior>(
                ScrollViewKeyboardDismissBehavior.values,
                source,
                ['keyboardDismissBehavior'],
              ) ??
              ScrollViewKeyboardDismissBehavior.manual,
          child: source.optionalChild(['child']),
        );
      },

      'SizedBox': (BuildContext context, DataSource source) {
        return SizedBox(
          width: source.v<double>(['width']),
          height: source.v<double>(['height']),
          child: source.optionalChild(['child']),
        );
      },

      'SizedBoxExpand': (BuildContext context, DataSource source) {
        return SizedBox.expand(child: source.optionalChild(['child']));
      },

      'SizedBoxShrink': (BuildContext context, DataSource source) {
        return SizedBox.shrink(child: source.optionalChild(['child']));
      },

      'Spacer': (BuildContext context, DataSource source) {
        return Spacer(flex: source.v<int>(['flex']) ?? 1);
      },

      'Stack': (BuildContext context, DataSource source) {
        return Stack(
          alignment:
              ArgumentDecoders.alignment(source, ['alignment']) ??
              AlignmentDirectional.topStart,
          textDirection: ArgumentDecoders.enumValue<TextDirection>(
            TextDirection.values,
            source,
            ['textDirection'],
          ),
          fit:
              ArgumentDecoders.enumValue<StackFit>(StackFit.values, source, [
                'fit',
              ]) ??
              StackFit.loose,
          clipBehavior:
              ArgumentDecoders.enumValue<Clip>(Clip.values, source, [
                'clipBehavior',
              ]) ??
              Clip.hardEdge,
          children: source.childList(['children']),
        );
      },

      'Text': (BuildContext context, DataSource source) {
        String? text = source.v<String>(['text']);
        if (text == null) {
          final builder = StringBuffer();
          final int count = source.length(['text']);
          for (var index = 0; index < count; index += 1) {
            builder.write(source.v<String>(['text', index]) ?? '');
          }
          text = builder.toString();
        }
        final double? textScaleFactor = source.v<double>(['textScaleFactor']);
        return Text(
          text,
          style: ArgumentDecoders.textStyle(source, ['style']),
          strutStyle: ArgumentDecoders.strutStyle(source, ['strutStyle']),
          textAlign: ArgumentDecoders.enumValue<TextAlign>(
            TextAlign.values,
            source,
            ['textAlign'],
          ),
          textDirection: ArgumentDecoders.enumValue<TextDirection>(
            TextDirection.values,
            source,
            ['textDirection'],
          ),
          locale: ArgumentDecoders.locale(source, ['locale']),
          softWrap: source.v<bool>(['softWrap']),
          overflow: ArgumentDecoders.enumValue<TextOverflow>(
            TextOverflow.values,
            source,
            ['overflow'],
          ),
          textScaler: textScaleFactor == null
              ? null
              : TextScaler.linear(textScaleFactor),
          maxLines: source.v<int>(['maxLines']),
          semanticsLabel: source.v<String>(['semanticsLabel']),
          textWidthBasis: ArgumentDecoders.enumValue<TextWidthBasis>(
            TextWidthBasis.values,
            source,
            ['textWidthBasis'],
          ),
          textHeightBehavior: ArgumentDecoders.textHeightBehavior(source, [
            'textHeightBehavior',
          ]),
        );
      },

      'Wrap': (BuildContext context, DataSource source) {
        return Wrap(
          direction:
              ArgumentDecoders.enumValue<Axis>(Axis.values, source, [
                'direction',
              ]) ??
              Axis.horizontal,
          alignment:
              ArgumentDecoders.enumValue<WrapAlignment>(
                WrapAlignment.values,
                source,
                ['alignment'],
              ) ??
              WrapAlignment.start,
          spacing: source.v<double>(['spacing']) ?? 0.0,
          runAlignment:
              ArgumentDecoders.enumValue<WrapAlignment>(
                WrapAlignment.values,
                source,
                ['runAlignment'],
              ) ??
              WrapAlignment.start,
          runSpacing: source.v<double>(['runSpacing']) ?? 0.0,
          crossAxisAlignment:
              ArgumentDecoders.enumValue<WrapCrossAlignment>(
                WrapCrossAlignment.values,
                source,
                ['crossAxisAlignment'],
              ) ??
              WrapCrossAlignment.start,
          textDirection: ArgumentDecoders.enumValue<TextDirection>(
            TextDirection.values,
            source,
            ['textDirection'],
          ),
          verticalDirection:
              ArgumentDecoders.enumValue<VerticalDirection>(
                VerticalDirection.values,
                source,
                ['verticalDirection'],
              ) ??
              VerticalDirection.down,
          clipBehavior:
              ArgumentDecoders.enumValue<Clip>(Clip.values, source, [
                'clipBehavior',
              ]) ??
              Clip.none,
          children: source.childList(['children']),
        );
      },
    };
