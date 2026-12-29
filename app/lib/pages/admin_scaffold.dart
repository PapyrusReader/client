import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/config/page_history.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';

class AdminScaffold extends StatelessWidget {
  const AdminScaffold({super.key, required this.title, required this.body, this.actions = const []});

  final String title;
  final Widget body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall;

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LibraryPageHeader(
              title: title,
              compact: compact,
              actions: actions,
              leading: compact
                  ? BackButton(onPressed: () => context.canPop() ? popAppPage(context) : context.go('/library/books'))
                  : null,
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}
