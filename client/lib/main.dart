import 'package:flutter/material.dart';

void main() => runApp(const AlbionMarketAssistant());

class AlbionMarketAssistant extends StatelessWidget {
  const AlbionMarketAssistant({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Albion Market Assistant',
        theme: ThemeData(colorSchemeSeed: const Color(0xff8b6136)),
        home: Scaffold(
          appBar: AppBar(title: const Text('Albion Asia')),
          body: const Center(child: Text('Сервер рыночных данных')),
        ),
      );
}
