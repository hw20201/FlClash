part of 'list.dart';

class ProxiesListView extends ConsumerWidget {
  const ProxiesListView({super.key, this.applyGroupVisibility = false});

  final bool applyGroupVisibility;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final groups = ref.watch(
      (applyGroupVisibility
              ? proxyPageListStateProvider
              : proxiesListStateProvider)
          .select((state) => state.groups),
    );
    final isSearching = ref.watch(
      queryProvider(
        QueryTag.proxies,
      ).select((query) => SearchQuery(query).isNotEmpty),
    );
    return NullStatusSwitcher(
      isEmpty: groups.isEmpty,
      isSearching: isSearching,
      nullStatus: NullStatus(
        illustration: NullStatusIllustration.proxies,
        label: appLocalizations.nullTip(appLocalizations.proxies),
      ),
      child: _GroupList(groups),
    );
  }
}
