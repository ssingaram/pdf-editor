import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import 'home.dart';
import 'state.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();
  runApp(PdfEditorApp(args: args));
}

class PdfEditorApp extends StatefulWidget {
  const PdfEditorApp({super.key, this.args = const []});
  final List<String> args;
  @override
  State<PdfEditorApp> createState() => _PdfEditorAppState();
}

class _PdfEditorAppState extends State<PdfEditorApp> {
  final EditorState state = EditorState();

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: accent, brightness: b),
          visualDensity: VisualDensity.standard,
        );
    return MaterialApp(
      title: 'PDF Editor',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: Home(s: state, initialPaths: widget.args),
    );
  }
}
