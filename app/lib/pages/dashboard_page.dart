import 'package:flutter/material.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/providers/dashboard_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/dashboard/continue_reading_card.dart';
import 'package:papyrus/widgets/dashboard/quick_stats_widget.dart';
import 'package:papyrus/widgets/dashboard/reading_goal_card.dart';
import 'package:papyrus/widgets/dashboard/recently_added_section.dart';
import 'package:papyrus/widgets/dashboard/weekly_activity_chart.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final _provider = DashboardProvider();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A covered dashboard must not recalculate reading totals on every save.
    _provider.attach(TickerMode.valuesOf(context).enabled ? context.read<DataStore>() : null);
  }

  @override
  void dispose() {
    _provider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final padding = libraryPageHorizontalPadding(context);
    final centered = context.select<PreferencesProvider, bool>((preferences) => preferences.pageAlignment == 'center');

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _provider.refresh,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(padding, Spacing.md, padding, padding),
            child: Align(
              alignment: centered ? Alignment.topCenter : Alignment.topLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: centered ? 1120 : double.infinity),
                child: ListenableBuilder(
                  listenable: _provider,
                  builder: (context, _) => _buildContent(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent() {
    final current = ContinueReadingCard(book: _provider.currentBook);
    final activity = WeeklyActivityChart(provider: _provider);
    final goals = ReadingGoalCard(goals: _provider.activeGoals);
    final recent = RecentlyAddedSection(books: _provider.recentlyAdded);
    final totals = QuickStatsWidget(stats: _provider.libraryStats);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final wide = width >= Breakpoints.desktopSmall && width >= MediaQuery.textScalerOf(context).scale(640);
        final gap = wide ? Spacing.lg : Spacing.md;
        final theme = Theme.of(context);
        final shape = theme.cardTheme.shape;

        final outline = (shape is OutlinedBorder ? shape : const RoundedRectangleBorder()).copyWith(
          side: BorderSide(color: theme.colorScheme.outlineVariant, width: BorderWidths.thin),
        );

        // The heading supplies its own vertical padding, just like StatSectionCard.
        const inset = Spacing.md + BorderWidths.thin;

        Widget section(Widget child, {bool hasHeading = true}) => Card.outlined(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: theme.colorScheme.surfaceContainerLow,
          shape: outline,
          child: Padding(
            padding: EdgeInsets.fromLTRB(inset, hasHeading ? BorderWidths.thin : inset, inset, inset),
            child: child,
          ),
        );

        final reading = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: gap,
          children: [section(current, hasHeading: false), section(activity), section(goals)],
        );

        final library = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: gap,
          children: [
            section(recent, hasHeading: recent.books.isNotEmpty),
            section(totals),
          ],
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_provider.isLoading) const AppLinearProgressIndicator(),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 2, child: reading),
                  SizedBox(width: gap),
                  Expanded(child: library),
                ],
              )
            else ...[
              reading,
              SizedBox(height: gap),
              library,
            ],
          ],
        );
      },
    );
  }
}
