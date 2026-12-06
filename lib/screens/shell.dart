import 'package:flutter/material.dart';

import '../platform/window_mode.dart';

import '../auth/auth_service.dart';
import '../license/license_service.dart';
import '../license/till_registry.dart';
import '../theme.dart';
import '../widgets/brand_mark.dart';
import '../widgets/change_password_dialog.dart';
import '../widgets/approval_pin.dart';
import '../widgets/pin_pad.dart';
import '../auth/quick_pin.dart';
import '../auth/permissions.dart';
import '../widgets/sync_chip.dart';
import '../modules/modules.dart';
import '../modules/staff_hours.dart';
import 'accounts_screen.dart';
import 'till_screen.dart';
import 'cashier_screen.dart';
import 'dashboard_screen.dart';
import 'finance_screen.dart';
import 'kitchen_screen.dart';
import '../data/local_store.dart';
import '../data/sync_service.dart';
import '../data/repo.dart';
import 'reports_screen.dart';
import 'cashup_screen.dart';
import 'menu_screen.dart';
import 'orders_screen.dart';
import 'settings_screen.dart';
import 'setup_wizard.dart';
import 'health_tab.dart';
import '../modules/reservations.dart';
import '../platform/power_check.dart';
import 'special_requests_screen.dart';
import 'staff_screen.dart';
import 'stock_screen.dart';

class _Tab {
  const _Tab(this.label, this.icon, this.build, [this.group = '']);
  final String label;
  final IconData icon;
  final Widget Function() build;

  /// Heading the tab sits under in the side menu.
  final String group;
}

const _roleNames = {
  'cashier': 'Cashier',
  'kitchen': 'Kitchen',
  'stock': 'Stock',
  'admin': 'Admin',
  'supervisor': 'Supervisor',
};

/// Top bar plus the screens each role may use.
class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  /// Unsent sales are saved under the person who made them, so warn before someone else signs in over them.
  Future<void> _confirmLogout(BuildContext context, AuthService auth) async {
    // One question at most: the open shift (staff hours module) and changes not sent yet.
    final shift = StaffClock.enabled ? StaffClock.openShift(auth.currentUserId) : null;
    final pending = LocalStore.pendingCount;
    if (shift == null && pending == 0) {
      auth.signOut();
      return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(shift != null ? 'Sign out - and clock out?' : 'Some changes have not been sent'),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (shift != null)
              Text('You are still clocked in (since ${StaffClock.hhmm(parseTime(shift['clock_in']))}).'),
            if (shift != null && pending > 0) const SizedBox(height: 12),
            if (pending > 0)
              Text('$pending change${pending == 1 ? '' : 's'} on this device ${pending == 1 ? 'has' : 'have'} not reached the server yet. '
                  'They stay on this device and are sent the next time someone signs in here.',
                  style: const TextStyle(color: Brand.amber, fontWeight: FontWeight.w600)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Stay signed in')),
          if (shift != null) ...[
            TextButton(onPressed: () => Navigator.pop(ctx, 'stay'), child: const Text('Sign out, stay on shift')),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'out'), child: const Text('Clock out and sign out')),
          ] else
            FilledButton(onPressed: () => Navigator.pop(ctx, 'go'), child: const Text('Sign out anyway')),
        ],
      ),
    );
    if (choice == null) return;
    if (choice == 'out' && shift != null) await StaffClock.clockOut(shift);
    auth.signOut();
  }

  int _index = 0;

  /// Staff hours module: who has been asked "clock in now?" since the app opened (once each, so
  /// switching people with a PIN does not ask again and again).
  static final Set<String> _clockAsked = {};

  void _maybeAskClockIn() {
    final me = AuthService.instance.currentUserId;
    if (me == null || _clockAsked.contains(me)) return;
    if (!StaffClock.enabled || Modules.value<bool>('clock_prompt', true) != true) return;
    _clockAsked.add(me);
    if (StaffClock.openShift(me) != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // Checks the database first, in case this person already clocked in on another till.
      if (await StaffClock.toggle(context, onlyIn: true)) setState(() {});
    });
  }

  /// Once per person signed in: share this till's licence key with the other tills (admin) and
  /// report in, so the licence's till count is up to date.
  static String? _reportedFor;
  void _afterSignIn() {
    final me = AuthService.instance.currentUserId;
    if (me == null || _reportedFor == me) return;
    _reportedFor = me;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await LicenseService.instance.shareWithTills(isAdmin: AuthService.instance.role == 'admin');
      await TillRegistry.instance.report();
    });
  }

  List<_Tab> _tabsFor(String role) {
    const order = _Tab('Order', Icons.point_of_sale, _cashier, 'Till');
    const kitchen = _Tab('Kitchen', Icons.soup_kitchen, _kitchen, 'Till');
    const dash = _Tab('Dashboard', Icons.dashboard_outlined, _dashboard, 'Money');
    const staff = _Tab('Staff', Icons.badge_outlined, _staff, 'Admin');
    const requests = _Tab('Requests', Icons.edit_note, _requests, 'Stock & menu');
    const orders = _Tab('Orders', Icons.receipt_long, _orders, 'Till');
    const cashup = _Tab('Cash-up', Icons.account_balance_wallet_outlined, _cashup, 'Money');
    const menu = _Tab('Menu', Icons.restaurant_menu, _menu, 'Stock & menu');
    const stock = _Tab('Stock', Icons.inventory_2_outlined, _stock, 'Stock & menu');
    const reports = _Tab('Reports', Icons.bar_chart, _reports, 'Money');
    const finance = _Tab('Finance', Icons.account_balance_outlined, _finance, 'Money');
    const till = _Tab('Till money', Icons.payments_outlined, _till, 'Till');
    const accounts = _Tab('Accounts', Icons.account_balance_wallet, _accounts, 'Money');
    const settings = _Tab('Settings', Icons.settings_outlined, _settings, 'Admin');
    const bookings = _Tab('Bookings', Icons.event_seat_outlined, _bookings, 'Till');
    final book = Reservations.enabled;
    switch (role) {
      case 'cashier':
        return [order, orders, if (book) bookings, if (Perms.canPayout) till];
      case 'kitchen':
        return const [kitchen];
      case 'stock':
        return const [stock, dash];
      case 'supervisor':
        return [order, kitchen, orders, if (book) bookings, till, cashup, accounts, dash];
      case 'admin':
        return [order, orders, if (book) bookings, till, kitchen, dash, reports, cashup, accounts, finance, stock, menu, requests, staff, settings];
      default:
        return const [dash];
    }
  }

  static Widget _cashier() => const CashierScreen();
  static Widget _kitchen() => const KitchenScreen();
  static Widget _dashboard() => const DashboardScreen();
  static Widget _staff() => const StaffScreen();
  static Widget _requests() => const SpecialRequestsScreen();
  static Widget _orders() => const OrdersScreen();
  static Widget _cashup() => const CashUpScreen();
  static Widget _menu() => const MenuScreen();
  static Widget _stock() => const StockScreen();
  static Widget _reports() => const ReportsScreen();
  static Widget _finance() => const FinanceScreen();
  static Widget _till() => const TillScreen();
  static Widget _accounts() => const AccountsScreen();
  static Widget _settings() => const SettingsScreen();
  static Widget _bookings() => const ReservationsScreen();

  @override
  Widget build(BuildContext context) {
    final auth = AuthService.instance;
    _maybeAskClockIn();
    SetupWizard.maybeShow(context);
    _afterSignIn();
    final tabs = _tabsFor(auth.role);
    if (_index >= tabs.length) _index = 0;
    final wide = MediaQuery.of(context).size.width >= 760;
    final showNav = tabs.length > 1;

    // Rebuild when synced data changes, so a new company name or logo shows at once.
    return ListenableBuilder(
      listenable: SyncService.instance,
      builder: (context, _) => Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            const BrandMark(size: 34),
            const SizedBox(width: 12),
            Flexible(
              child: Text(companyDisplayName(),
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
        actions: [
          const SyncChip(),
          if (StaffClock.enabled) const ClockChip(),
          if (wide)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Center(
                child: Text('${auth.fullName} · ${_roleNames[auth.role] ?? auth.role}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          PopupMenuButton<String>(
            tooltip: 'Account',
            icon: const Icon(Icons.account_circle, color: Brand.gold),
            onSelected: (v) {
              if (v == 'password') showChangePasswordDialog(context);
              if (v == 'pin') showSetApprovalPinDialog(context);
              if (v == 'signin_pin') showSetSignInPinDialog(context).then((_) => setState(() {}));
              if (v == 'lock') auth.lock();
              if (v == 'training') {
                (LocalStore.training ? confirmStopTraining(context) : startTrainingMode(context)).then((_) => setState(() {}));
              }
              if (v == 'logout') _confirmLogout(context, auth);
              if (v == 'fullscreen') {
                WindowMode.instance.fullScreen
                    ? WindowMode.instance.confirmLeave()
                    : WindowMode.instance.set(true, target: 'current');
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                enabled: false,
                child: Text('${auth.fullName} · ${_roleNames[auth.role] ?? auth.role}'),
              ),
              if (QuickPins.hasPin(auth.currentUserId))
                const PopupMenuItem(
                    value: 'lock',
                    child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.lock_outline),
                        title: Text('Lock till'),
                        subtitle: Text('Come back with your PIN'))),
              if (WindowMode.instance.supported)
                PopupMenuItem(
                    value: 'fullscreen',
                    child: Text(WindowMode.instance.fullScreen ? 'Leave full screen (Esc)' : 'Full screen (F11)')),
              if (LocalStore.training || const ['admin', 'supervisor'].contains(auth.role))
                PopupMenuItem(value: 'training', child: Text(LocalStore.training ? 'End training mode' : 'Start training mode')),
              const PopupMenuItem(value: 'password', child: Text('Change my password')),
              PopupMenuItem(
                  value: 'signin_pin',
                  child: Text(QuickPins.hasPin(auth.currentUserId) ? 'Change my sign-in PIN' : 'Set my sign-in PIN')),
              if (const ['admin', 'supervisor'].contains(auth.role))
                const PopupMenuItem(value: 'pin', child: Text('Set my approval PIN')),
              PopupMenuItem(
                  value: 'logout',
                  child: Text(QuickPins.hasPin(auth.currentUserId) ? 'Log out (removes my PIN from this till)' : 'Log out')),
            ],
          ),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(3),
          child: ColoredBox(
              color: Brand.gold, child: SizedBox(height: 3, width: double.infinity)),
        ),
      ),
      body: Row(
        children: [
          if (showNav && wide)
            _SideMenu(tabs: tabs, index: _index, onTap: (i) => setState(() => _index = i)),
          Expanded(
            child: Column(children: [
              ListenableBuilder(
                listenable: LicenseService.instance,
                builder: (context, _) => !LicenseService.instance.expiringSoon
                    ? const SizedBox.shrink()
                    : Container(
                        width: double.infinity,
                        color: const Color(0xFFFFF3CD),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        child: Text(
                            LicenseService.instance.inGrace
                                ? 'Your license ended on ${LicenseService.fmt(LicenseService.instance.expires)}. The till keeps working for ${LicenseService.instance.graceLeft} more day${LicenseService.instance.graceLeft == 1 ? '' : 's'}: enter a new key (sign-in screen) before then.'
                                : LicenseService.instance.daysLeft < 1
                                ? 'Your license ends today. Sign out and enter a new license key before the till locks.'
                                : 'Your license ends in ${LicenseService.instance.daysLeft} day${LicenseService.instance.daysLeft == 1 ? '' : 's'} (${LicenseService.fmt(LicenseService.instance.expires)}). Ask for a new key; it is entered on the sign-in screen.',
                            style: const TextStyle(color: Color(0xFF7A5B00), fontWeight: FontWeight.w700)),
                      ),
              ),
              if (auth.usingStandby)
                Container(
                  width: double.infinity,
                  color: const Color(0xFFFDE7EA),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: const Text(
                      'Running on the STANDBY server: the main server could not be reached. Sales carry on as normal. '
                      'Do not switch the old main server back on as the server - ask your supplier to set it up again from the standby.',
                      style: TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
                ),
              if (PowerCheck.uncleanLastTime && const ['admin', 'supervisor'].contains(auth.role))
                Material(
                  color: const Color(0xFFE8F0FE),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    child: Row(children: [
                      const Icon(Icons.power_off_outlined, color: Brand.navy),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                            'RestoPOS did not close properly last time (power cut or the PC switched off). Nothing was lost: '
                            'sales are saved on the till as they are made${LocalStore.pendingCount > 0 ? ', and ${LocalStore.pendingCount} changes are being sent now' : ''}. '
                            'A UPS (battery backup) on the server PC and router keeps the store running through power cuts.',
                            style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w600)),
                      ),
                      TextButton(onPressed: () => setState(PowerCheck.dismiss), child: const Text('OK')),
                    ]),
                  ),
                ),
              if (LocalStore.training)
                Material(
                  color: const Color(0xFFE07B00),
                  child: InkWell(
                    onTap: () => confirmStopTraining(context).then((_) => setState(() {})),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      child: Row(children: [
                        Icon(Icons.school, color: Colors.white),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text('TRAINING MODE - practice only, nothing is recorded. Do not take real money.',
                              style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                        ),
                        Text('End training', style: TextStyle(color: Colors.white, decoration: TextDecoration.underline)),
                      ]),
                    ),
                  ),
                ),
              // Sales that have waited long are at risk if this device is lost or its browser data is cleared.
              if ((LocalStore.oldestPendingAge ?? Duration.zero) > const Duration(minutes: 10))
                Container(
                  width: double.infinity,
                  color: const Color(0xFFFDE7EA),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Text(
                      '${LocalStore.pendingCount} changes on this device have not reached the server for '
                      '${LocalStore.oldestPendingAge!.inMinutes} minutes. Check the internet. Do not clear the browser data or sign out until this is gone.',
                      style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
                ),
              Expanded(child: tabs[_index].build()),
            ]),
          ),
        ],
      ),
      drawer: showNav && !wide && tabs.length > 5
          ? Drawer(
              backgroundColor: Brand.navy,
              child: SafeArea(
                child: ListView(children: [
                  for (var i = 0; i < tabs.length; i++) ...[
                    if (i == 0 || tabs[i].group != tabs[i - 1].group)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                        child: Text(tabs[i].group.toUpperCase(),
                            style: const TextStyle(color: Color(0xFF7F8DB5), fontSize: 11, fontWeight: FontWeight.w800)),
                      ),
                    ListTile(
                      leading: Icon(tabs[i].icon,
                          color: i == _index ? Brand.gold : const Color(0xFFB8C3DE)),
                      title: Text(tabs[i].label,
                          style: TextStyle(
                              color: i == _index ? Brand.gold : Colors.white,
                              fontWeight: i == _index ? FontWeight.w700 : FontWeight.w400)),
                      selected: i == _index,
                      onTap: () {
                        setState(() => _index = i);
                        Navigator.pop(context);
                      },
                    ),
                  ],
                ]),
              ),
            )
          : null,
      bottomNavigationBar: showNav && !wide && tabs.length <= 5
          ? NavigationBarTheme(
              data: const NavigationBarThemeData(
                labelTextStyle: WidgetStatePropertyAll(
                    TextStyle(color: Colors.white, fontSize: 12)),
              ),
              child: NavigationBar(
                backgroundColor: Brand.navy,
                indicatorColor: Brand.navyLight,
                selectedIndex: _index,
                onDestinationSelected: (i) => setState(() => _index = i),
                destinations: [
                  for (final t in tabs)
                    NavigationDestination(
                      icon: Icon(t.icon, color: const Color(0xFFB8C3DE)),
                      selectedIcon: Icon(t.icon, color: Brand.gold),
                      label: t.label,
                    ),
                ],
              ),
            )
          : null,
    ));
  }
}

/// Side menu for wide screens: icons with labels, grouped under small headings,
/// scrolls when the window is short.
class _SideMenu extends StatelessWidget {
  const _SideMenu({required this.tabs, required this.index, required this.onTap});
  final List<_Tab> tabs;
  final int index;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    const soft = Color(0xFFB8C3DE);
    final grouped = tabs.map((t) => t.group).toSet().length > 1;
    final children = <Widget>[];
    String? lastGroup;
    for (var i = 0; i < tabs.length; i++) {
      final t = tabs[i];
      if (grouped && t.group != lastGroup) {
        lastGroup = t.group;
        children.add(Padding(
          padding: const EdgeInsets.fromLTRB(6, 14, 6, 4),
          child: Text(t.group.toUpperCase(),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF7F8DB5), fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 0.6)),
        ));
      }
      final selected = i == index;
      children.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Material(
          color: selected ? Brand.navyLight : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => onTap(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(children: [
                Icon(t.icon, color: selected ? Brand.gold : soft),
                const SizedBox(height: 3),
                Text(t.label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: selected ? Brand.gold : soft,
                        fontSize: 12,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w400)),
              ]),
            ),
          ),
        ),
      ));
    }
    return Container(
      width: 92,
      color: Brand.navy,
      child: ListView(padding: const EdgeInsets.only(bottom: 12), children: children),
    );
  }
}
