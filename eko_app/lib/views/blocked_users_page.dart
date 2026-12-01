import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:eko_app/localization/generated/app_localizations.dart';
import 'package:eko_app/providers/current_user_provider.dart';
import 'package:eko_app/providers/pool_providers.dart';
import 'package:eko_app/types/user.dart';
import 'package:eko_app/utilities/constants.dart' as c;
import 'package:eko_app/utilities/supabase_ref.dart';
import 'package:eko_app/widgets/common/infinite_scrolly.dart';
import 'package:eko_app/widgets/loading/shimmer_loaders.dart';
import 'package:eko_app/widgets/scaffolds/app_scaffold.dart';
import 'package:eko_app/widgets/scaffolds/eko_app_bar.dart';
import 'package:eko_app/widgets/users/user_card.dart';

class BlockedUsersPage extends ConsumerStatefulWidget {
  const BlockedUsersPage({super.key});

  @override
  ConsumerState<BlockedUsersPage> createState() => _BlockedUsersPageState();
}

class _BlockedUsersPageState extends ConsumerState<BlockedUsersPage> {
  /// Users unblocked from this page. They stay in the list so a mistaken
  /// unblock can be undone, until the next refresh drops them.
  final Set<String> _unblocked = {};
  final Set<String> _pending = {};

  Future<(List<MapEntry<String, Never?>>, bool)> getter(
    List<MapEntry<String, Never?>> data,
  ) async {
    const chunkSize = c.usersOnSearch;
    final lastUid = data.isEmpty ? null : data.last.key;
    final rows = await supabase.rpc(
      'paginated_blocked_users',
      params: {'p_limit': chunkSize, 'p_last_uid': lastUid},
    );

    final rowList = rows as List<dynamic>? ?? [];
    final userList = rowList
        .map((row) => UserModel.fromJson(Map<String, dynamic>.from(row as Map)))
        .toList();

    // get_user_by_id hides blocked users, so UserCard relies on the pool
    ref.read(userPoolProvider).putAll(userList);
    return (
      userList.map((user) => MapEntry(user.uid, null)).toList(),
      userList.length < chunkSize,
    );
  }

  Future<void> onRefresh() async {
    setState(_unblocked.clear);
  }

  Future<void> toggleBlock(String uid) async {
    if (_pending.contains(uid)) return;
    setState(() => _pending.add(uid));
    final notifier = ref.read(currentUserProvider.notifier);
    final wasUnblocked = _unblocked.contains(uid);
    try {
      if (wasUnblocked) {
        await notifier.blockUser(uid);
      } else {
        await notifier.unBlockUser(uid);
      }
      if (!mounted) return;
      setState(() {
        wasUnblocked ? _unblocked.remove(uid) : _unblocked.add(uid);
      });
    } catch (e) {
      debugPrint('toggleBlock error: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.defaultErrorTitle),
        ),
      );
    } finally {
      if (mounted) setState(() => _pending.remove(uid));
    }
  }

  Widget actionButton(UserModel user) {
    final width = c.widthGetter(context);
    final buttonWidth = (width * 0.22).clamp(92.0, 120.0).toDouble();
    final buttonHeight = (width * 0.07).clamp(34.0, 40.0).toDouble();
    final colors = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final isBlocked = !_unblocked.contains(user.uid);
    return InkWell(
      onTap: _pending.contains(user.uid) ? null : () => toggleBlock(user.uid),
      child: Container(
        width: buttonWidth,
        height: buttonHeight,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.all(Radius.circular(10)),
          color: isBlocked ? colors.outlineVariant : colors.primaryContainer,
        ),
        child: Text(
          isBlocked ? l10n.unblock : l10n.block,
          maxLines: 1,
          style: TextStyle(color: colors.onSurface),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      appBar: EkoAppBar(
        title: Text(AppLocalizations.of(context)!.blockedAccounts),
      ),
      body: InfiniteScrolly<String, Never?>(
        getter: getter,
        widget: (uid) => UserCard(
          uid: uid,
          // blocked profiles can't be opened
          onCardPressed: (_) {},
          actionWidget: actionButton,
        ),
        onRefresh: onRefresh,
        initialLoadingWidget: UserLoader(),
      ),
    );
  }
}
