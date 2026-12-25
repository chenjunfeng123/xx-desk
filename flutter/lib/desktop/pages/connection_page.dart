// main window right pane

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/connection_page_title.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';
import 'package:flutter_hbb/models/peer_model.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/peer_tab_page.dart';
import '../../common/widgets/autocomplete.dart';
import '../../mobile/widgets/dialog.dart' show showServerSettings;
import '../../models/platform_model.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;

class OnlineStatusWidget extends StatefulWidget {
  const OnlineStatusWidget({Key? key, this.onSvcStatusChanged})
      : super(key: key);

  final VoidCallback? onSvcStatusChanged;

  @override
  State<OnlineStatusWidget> createState() => _OnlineStatusWidgetState();
}

/// State for the connection page.
class _OnlineStatusWidgetState extends State<OnlineStatusWidget> {
  final _svcStopped = Get.find<RxBool>(tag: 'stop-service');
  Timer? _updateTimer;

  double get em => 14.0;
  double? get height => bind.isIncomingOnly() ? null : em * 3;

  @override
  void initState() {
    super.initState();
    _updateTimer = periodic_immediate(Duration(seconds: 1), () async {
      updateStatus();
    });
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isIncomingOnly = bind.isIncomingOnly();
    startServiceWidget() => Offstage(
          offstage: !_svcStopped.value,
          child: InkWell(
                  onTap: () async {
                    await start_service(true);
                  },
                  child: Text(translate("Start service"),
                      style: TextStyle(
                          decoration: TextDecoration.underline, fontSize: em)))
              .marginOnly(left: em),
        );

    basicWidget() {
      final dotColor = _svcStopped.value ||
              stateGlobal.svcStatus.value == SvcStatus.connecting
          ? kColorWarn
          : (stateGlobal.svcStatus.value == SvcStatus.ready
              ? const Color(0xFF10B981)
              : const Color(0xFFEF4444));
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            height: 9,
            width: 9,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dotColor,
              boxShadow: [
                BoxShadow(
                  color: dotColor.withOpacity(0.45),
                  blurRadius: 6,
                ),
              ],
            ),
          ).marginOnly(left: 18, right: 10),
          Container(
            width: isIncomingOnly ? 226 : null,
            child: _buildConnStatusMsg(),
          ),
          // stop
          if (!isIncomingOnly) startServiceWidget(),
        ],
      );
    }

    return Container(
      height: height,
      child: Obx(() => isIncomingOnly
          ? Column(
              children: [
                basicWidget(),
                Align(
                        child: startServiceWidget(),
                        alignment: Alignment.centerLeft)
                    .marginOnly(top: 2.0, left: 22.0),
              ],
            )
          : basicWidget()),
    ).paddingOnly(right: isIncomingOnly ? 8 : 0);
  }

  _buildConnStatusMsg() {
    widget.onSvcStatusChanged?.call();
    return Text(
      _svcStopped.value
          ? translate("Service is not running")
          : stateGlobal.svcStatus.value == SvcStatus.connecting
              ? translate("connecting_status")
              : stateGlobal.svcStatus.value == SvcStatus.notReady
                  ? translate("not_ready_status")
                  : translate('Ready'),
      style: TextStyle(fontSize: em),
    );
  }

  updateStatus() async {
    final status =
        jsonDecode(await bind.mainGetConnectStatus()) as Map<String, dynamic>;
    final statusNum = status['status_num'] as int;
    if (statusNum == 0) {
      stateGlobal.svcStatus.value = SvcStatus.connecting;
    } else if (statusNum == -1) {
      stateGlobal.svcStatus.value = SvcStatus.notReady;
    } else if (statusNum == 1) {
      stateGlobal.svcStatus.value = SvcStatus.ready;
    } else {
      stateGlobal.svcStatus.value = SvcStatus.notReady;
    }
    try {
      stateGlobal.videoConnCount.value = status['video_conn_count'] as int;
    } catch (_) {}
  }
}

/// Connection page for connecting to a remote peer.
class ConnectionPage extends StatefulWidget {
  const ConnectionPage({Key? key}) : super(key: key);

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

/// State for the connection page.
class _ConnectionPageState extends State<ConnectionPage>
    with SingleTickerProviderStateMixin, WindowListener {
  /// Controller for the id input bar.
  final _idController = IDTextEditingController();

  final RxBool _idInputFocused = false.obs;
  final FocusNode _idFocusNode = FocusNode();
  final TextEditingController _idEditingController = TextEditingController();

  String selectedConnectionType = 'Connect';

  bool isWindowMinimized = false;

  final AllPeersLoader _allPeersLoader = AllPeersLoader();

  // https://github.com/flutter/flutter/issues/157244
  Iterable<Peer> _autocompleteOpts = [];

  final _menuOpen = false.obs;

  bool _isLanDirectMode = false;
  List<String> _localLanIps = [];
  bool _directServerEnabled = true;
  String _configuredIdServer = '';
  bool _hasServerKey = false;
  bool _isUsingPublicServer = true;

  Future<void> _refreshServerState() async {
    String idServer = '';
    bool hasKey = false;
    bool usingPublic = true;
    try {
      final options =
          jsonDecode(await bind.mainGetOptions()) as Map<String, dynamic>;
      idServer = (options['custom-rendezvous-server'] as String? ?? '').trim();
      hasKey = (options['key'] as String? ?? '').trim().isNotEmpty;
    } catch (_) {}
    try {
      usingPublic = await bind.mainIsUsingPublicServer();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _configuredIdServer = idServer;
        _hasServerKey = hasKey;
        _isUsingPublicServer = usingPublic;
      });
    }
  }

  Future<void> _refreshLanState() async {
    final ips = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (!ip.startsWith('169.254.') && !ips.contains(ip)) {
            ips.add(ip);
          }
        }
      }
    } catch (_) {}
    bool directEnabled = true;
    try {
      directEnabled = await mainGetBoolOption(kOptionDirectServer);
    } catch (_) {}
    if (mounted) {
      setState(() {
        _localLanIps = ips;
        _directServerEnabled = directEnabled;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init(setState);
    _idFocusNode.addListener(onFocusChanged);
    _refreshLanState();
    _refreshServerState();
    if (_idController.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (lastRemoteId != _idController.id) {
          setState(() {
            _idController.id = lastRemoteId;
          });
        }
      });
    }
    Get.put<TextEditingController>(_idEditingController);
    Get.put<IDTextEditingController>(_idController);
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    _idController.dispose();
    windowManager.removeListener(this);
    _allPeersLoader.clear();
    _idFocusNode.removeListener(onFocusChanged);
    _idFocusNode.dispose();
    _idEditingController.dispose();
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    if (Get.isRegistered<TextEditingController>()) {
      Get.delete<TextEditingController>();
    }
    super.dispose();
  }

  @override
  void onWindowEvent(String eventName) {
    super.onWindowEvent(eventName);
    if (eventName == 'minimize') {
      isWindowMinimized = true;
    } else if (eventName == 'maximize' || eventName == 'restore') {
      if (isWindowMinimized && isWindows) {
        // windows can't update when minimized.
        Get.forceAppUpdate();
      }
      isWindowMinimized = false;
    }
  }

  @override
  void onWindowEnterFullScreen() {
    // Remove edge border by setting the value to zero.
    stateGlobal.resizeEdgeSize.value = 0;
  }

  @override
  void onWindowLeaveFullScreen() {
    // Restore edge border to default edge size.
    stateGlobal.resizeEdgeSize.value = stateGlobal.isMaximized.isTrue
        ? kMaximizeEdgeSize
        : windowResizeEdgeSize;
  }

  @override
  void onWindowClose() {
    super.onWindowClose();
    bind.mainOnMainWindowClose();
  }

  void onFocusChanged() {
    _idInputFocused.value = _idFocusNode.hasFocus;
    if (_idFocusNode.hasFocus) {
      if (_allPeersLoader.needLoad) {
        _allPeersLoader.getAllPeers();
      }

      final textLength = _idEditingController.value.text.length;
      // Select all to facilitate removing text, just following the behavior of address input of chrome.
      _idEditingController.selection =
          TextSelection(baseOffset: 0, extentOffset: textLength);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isOutgoingOnly = bind.isOutgoingOnly();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor =
        isDark ? const Color(0xFF262B38) : const Color(0xFFE5E7EB);
    return Column(
      children: [
        Expanded(
            child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
              child: _buildRemoteIDTextField(context),
            ),
            Divider(height: 1, color: dividerColor)
                .paddingSymmetric(horizontal: 20),
            const SizedBox(height: 6),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: PeerTabPage(),
              ),
            ),
          ],
        )),
        if (!isOutgoingOnly) Divider(height: 1, color: dividerColor),
        if (!isOutgoingOnly) OnlineStatusWidget()
      ],
    );
  }

  /// Callback for the connect button.
  /// Connects to the selected peer.
  void onConnect(
      {bool isFileTransfer = false,
      bool isViewCamera = false,
      bool isTerminal = false,
      bool isTcpTunneling = false}) {
    var id = _idController.id;
    connect(context, id,
        isFileTransfer: isFileTransfer,
        isViewCamera: isViewCamera,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling);
  }

  MenuEntrySubMenu<String> _requestApprovalMenu(BuildContext context) {
    MenuEntryButton<String> action(String title,
            {bool isFileTransfer = false,
            bool isViewCamera = false,
            bool isTerminal = false,
            bool isTcpTunneling = false}) =>
        MenuEntryButton<String>(
          childBuilder: (style) => Text(translate(title), style: style),
          proc: () => connect(context, _idController.id,
              loginMethod: 'request-approval',
              isFileTransfer: isFileTransfer,
              isViewCamera: isViewCamera,
              isTerminal: isTerminal,
              isTcpTunneling: isTcpTunneling),
          padding: EdgeInsets.symmetric(horizontal: kDesktopMenuPadding.left),
          dismissOnClicked: true,
        );

    return MenuEntrySubMenu<String>(
      text: translate('Request approval'),
      dismissParentOnCanceled: true,
      padding: EdgeInsets.symmetric(horizontal: kDesktopMenuPadding.left),
      arrowScale: MenuConfig.iconScale,
      entries: [
        action('Connect'),
        action('Transfer file', isFileTransfer: true),
        if (!isViewCameraMenuHidden()) action('View camera', isViewCamera: true),
        if (!isTerminalMenuHidden())
          action('${translate('Terminal')} (beta)', isTerminal: true),
        if (isDesktop && !isTcpTunnelingMenuHidden())
          action('TCP tunneling', isTcpTunneling: true),
      ],
    );
  }

  Widget _buildModeSegmentedControl(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final trackBg = isDark ? const Color(0xFF13161F) : const Color(0xFFF1F5F9);
    final activeBg = isDark ? const Color(0xFF2563EB) : Colors.white;
    final activeFg = isDark ? Colors.white : const Color(0xFF0F172A);
    final inactiveFg = isDark ? Colors.white60 : const Color(0xFF64748B);

    Widget buildTab(
        String label, IconData icon, bool selected, VoidCallback onTap) {
      return InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
          decoration: BoxDecoration(
            color: selected ? activeBg : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            boxShadow: selected && !isDark
                ? [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.06),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: selected ? activeFg : inactiveFg),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? activeFg : inactiveFg,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackBg,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          buildTab('公网服务器', Icons.cloud_outlined, !_isLanDirectMode, () {
            if (_isLanDirectMode) {
              setState(() => _isLanDirectMode = false);
              _refreshServerState();
            }
          }),
          const SizedBox(width: 2),
          buildTab('局域网直连', Icons.lan_outlined, _isLanDirectMode, () {
            if (!_isLanDirectMode) {
              setState(() => _isLanDirectMode = true);
              _refreshLanState();
            }
          }),
        ],
      ),
    );
  }

  Widget _buildModeInfoStrip(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final stripBg = isDark ? const Color(0xFF141720) : const Color(0xFFF8FAFC);
    final borderColor =
        isDark ? const Color(0xFF262C3D) : const Color(0xFFE2E8F0);
    final mutedColor = isDark ? Colors.white60 : const Color(0xFF64748B);

    if (!_isLanDirectMode) {
      return Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: stripBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor, width: 1),
        ),
        child: Row(
          children: [
            Icon(
              !_isUsingPublicServer ? Icons.dns_rounded : Icons.public_outlined,
              size: 15,
              color: !_isUsingPublicServer
                  ? const Color(0xFF10B981)
                  : mutedColor,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      _configuredIdServer.isNotEmpty
                          ? '自建服务: $_configuredIdServer'
                          : (!_isUsingPublicServer
                              ? '已使用内置自建服务器'
                              : '当前使用默认服务器（可点击右侧配置自建服务）'),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: mutedColor),
                    ),
                  ),
                  if (_configuredIdServer.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: (_hasServerKey
                                ? const Color(0xFF10B981)
                                : kColorWarn)
                            .withOpacity(0.14),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        _hasServerKey ? '公钥已配置' : '未填公钥',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: _hasServerKey
                              ? const Color(0xFF10B981)
                              : kColorWarn,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              borderRadius: BorderRadius.circular(7),
              onTap: () {
                showServerSettings(gFFI.dialogManager, (fn) {
                  fn();
                  _refreshServerState();
                });
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: MyTheme.accent.withOpacity(isDark ? 0.18 : 0.08),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.tune_rounded, size: 13, color: MyTheme.accent),
                    const SizedBox(width: 4),
                    Text(
                      '配置服务器',
                      style: TextStyle(
                        fontSize: 12,
                        color: MyTheme.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: stripBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        children: [
          Icon(Icons.wifi_tethering_rounded, size: 15, color: MyTheme.accent),
          const SizedBox(width: 7),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    _localLanIps.isEmpty
                        ? '本机 IP: 未检测到'
                        : '本机 IP: ${_localLanIps.first}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (_localLanIps.isNotEmpty)
                  Tooltip(
                    message: '复制本机 IP',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(5),
                      onTap: () {
                        Clipboard.setData(
                            ClipboardData(text: _localLanIps.first));
                        showToast('已复制 ${_localLanIps.first}');
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.copy_rounded,
                            size: 14, color: mutedColor),
                      ),
                    ),
                  ),
                Tooltip(
                  message: '刷新本机 IP',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(5),
                    onTap: _refreshLanState,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.refresh_rounded,
                          size: 14, color: mutedColor),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            width: 1,
            height: 16,
            color: borderColor,
            margin: const EdgeInsets.symmetric(horizontal: 10),
          ),
          Icon(
            _directServerEnabled
                ? Icons.verified_user_outlined
                : Icons.gpp_maybe_outlined,
            size: 14,
            color:
                _directServerEnabled ? const Color(0xFF10B981) : kColorWarn,
          ),
          const SizedBox(width: 5),
          Text(
            _directServerEnabled ? 'TCP 21118 监听中' : '直连监听已关',
            style: TextStyle(fontSize: 12, color: mutedColor),
          ),
          const SizedBox(width: 4),
          SizedBox(
            height: 22,
            child: Transform.scale(
              scale: 0.72,
              child: Switch(
                value: _directServerEnabled,
                onChanged: (v) async {
                  await mainSetBoolOption(kOptionDirectServer, v);
                  if (mounted) {
                    setState(() => _directServerEnabled = v);
                  }
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// UI for the remote ID TextField.
  /// Search for a peer.
  Widget _buildRemoteIDTextField(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF1B1F2A) : Colors.white;
    final borderColor =
        isDark ? const Color(0xFF292F3F) : const Color(0xFFE2E8F0);
    final inputBg = isDark ? const Color(0xFF141720) : const Color(0xFFF8FAFC);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withOpacity(0.035),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: getConnectionPageTitle(context, false)),
              const SizedBox(width: 12),
              _buildModeSegmentedControl(context),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: RawAutocomplete<Peer>(
                  optionsBuilder: (TextEditingValue textEditingValue) {
                    if (textEditingValue.text == '') {
                      _autocompleteOpts = const Iterable<Peer>.empty();
                    } else if (_allPeersLoader.peers.isEmpty &&
                        !_allPeersLoader.isPeersLoaded) {
                      Peer emptyPeer = Peer(
                        id: '',
                        username: '',
                        hostname: '',
                        alias: '',
                        platform: '',
                        tags: [],
                        hash: '',
                        password: '',
                        forceAlwaysRelay: false,
                        rdpPort: '',
                        rdpUsername: '',
                        loginName: '',
                        device_group_name: '',
                        note: '',
                      );
                      _autocompleteOpts = [emptyPeer];
                    } else {
                      String textWithoutSpaces =
                          textEditingValue.text.replaceAll(" ", "");
                      if (int.tryParse(textWithoutSpaces) != null) {
                        textEditingValue = TextEditingValue(
                          text: textWithoutSpaces,
                          selection: textEditingValue.selection,
                        );
                      }
                      String textToFind = textEditingValue.text.toLowerCase();
                      _autocompleteOpts = _allPeersLoader.peers
                          .where((peer) =>
                              peer.id.toLowerCase().contains(textToFind) ||
                              peer.username
                                  .toLowerCase()
                                  .contains(textToFind) ||
                              peer.hostname
                                  .toLowerCase()
                                  .contains(textToFind) ||
                              peer.alias.toLowerCase().contains(textToFind))
                          .toList();
                      _allPeersLoader.queryOnlines(_autocompleteOpts);
                    }
                    return _autocompleteOpts;
                  },
                  focusNode: _idFocusNode,
                  textEditingController: _idEditingController,
                  fieldViewBuilder: (
                    BuildContext context,
                    TextEditingController fieldTextEditingController,
                    FocusNode fieldFocusNode,
                    VoidCallback onFieldSubmitted,
                  ) {
                    updateTextAndPreserveSelection(
                        fieldTextEditingController, _idController.text);
                    return Obx(() => TextField(
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.visiblePassword,
                          focusNode: fieldFocusNode,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                            height: 1.3,
                          ),
                          maxLines: 1,
                          cursorColor: MyTheme.accent,
                          decoration: InputDecoration(
                            filled: true,
                            fillColor: inputBg,
                            counterText: '',
                            prefixIcon: Icon(
                              _isLanDirectMode
                                  ? Icons.lan_outlined
                                  : Icons.computer_rounded,
                              size: 18,
                              color: _idInputFocused.value
                                  ? MyTheme.accent
                                  : (isDark
                                      ? Colors.white54
                                      : const Color(0xFF94A3B8)),
                            ),
                            hintText: _idInputFocused.value
                                ? null
                                : (_isLanDirectMode
                                    ? '输入对方局域网 IP (如 192.168.1.88)'
                                    : translate('Enter Remote ID')),
                            hintStyle: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w400,
                              color: isDark
                                  ? Colors.white38
                                  : const Color(0xFF94A3B8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 12),
                          ),
                          controller: fieldTextEditingController,
                          selectAllOnFocus: isDesktop ? false : null,
                          inputFormatters: [IDTextInputFormatter()],
                          onChanged: (v) {
                            _idController.id = v;
                          },
                          onSubmitted: (_) {
                            onConnect();
                          },
                        ).workaroundFreezeLinuxMint());
                  },
                  onSelected: (option) {
                    setState(() {
                      _idController.id = option.id;
                      FocusScope.of(context).unfocus();
                    });
                  },
                  optionsViewBuilder: (BuildContext context,
                      AutocompleteOnSelected<Peer> onSelected,
                      Iterable<Peer> options) {
                    options = _autocompleteOpts;
                    double maxHeight = options.length * 50;
                    if (options.length == 1) {
                      maxHeight = 52;
                    } else if (options.length == 3) {
                      maxHeight = 146;
                    } else if (options.length == 4) {
                      maxHeight = 193;
                    }
                    maxHeight = maxHeight.clamp(0, 200);

                    return Align(
                      alignment: Alignment.topLeft,
                      child: Container(
                          decoration: BoxDecoration(
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.18),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Material(
                                elevation: 0,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxHeight: maxHeight,
                                    maxWidth: 360,
                                  ),
                                  child: _allPeersLoader.peers.isEmpty &&
                                          !_allPeersLoader.isPeersLoaded
                                      ? Container(
                                          height: 80,
                                          child: const Center(
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          ))
                                      : Padding(
                                          padding:
                                              const EdgeInsets.only(top: 5),
                                          child: ListView(
                                            children: options
                                                .map((peer) =>
                                                    AutocompletePeerTile(
                                                        onSelect: () =>
                                                            onSelected(peer),
                                                        peer: peer))
                                                .toList(),
                                          ),
                                        ),
                                ),
                              ))),
                    );
                  },
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 42,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: () {
                    onConnect();
                  },
                  icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                  label: Text(
                    translate("Connect"),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                height: 42,
                width: 42,
                decoration: BoxDecoration(
                  color: inputBg,
                  border: Border.all(color: borderColor),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Center(
                  child: StatefulBuilder(
                    builder: (context, setState) {
                      var offset = const Offset(0, 0);
                      return Obx(() => InkWell(
                            borderRadius: BorderRadius.circular(10),
                            child: SizedBox(
                              width: 42,
                              height: 42,
                              child: Center(
                                child: _menuOpen.value
                                    ? Transform.rotate(
                                        angle: pi,
                                        child:
                                            const Icon(IconFont.more, size: 15),
                                      )
                                    : const Icon(IconFont.more, size: 15),
                              ),
                            ),
                            onTapDown: (e) {
                              offset = e.globalPosition;
                            },
                            onTap: () async {
                              _menuOpen.value = true;
                              final x = offset.dx;
                              final y = offset.dy;
                              await mod_menu
                                  .showMenu(
                                context: context,
                                position: RelativeRect.fromLTRB(x, y, x, y),
                                items: [
                                  (
                                    'Transfer file',
                                    () => onConnect(isFileTransfer: true)
                                  ),
                                  if (!isViewCameraMenuHidden())
                                    (
                                      'View camera',
                                      () => onConnect(isViewCamera: true)
                                    ),
                                  if (!isTerminalMenuHidden())
                                    (
                                      '${translate('Terminal')} (beta)',
                                      () => onConnect(isTerminal: true)
                                    ),
                                  if (isDesktop && !isTcpTunnelingMenuHidden())
                                    (
                                      'TCP tunneling',
                                      () => onConnect(isTcpTunneling: true)
                                    ),
                                ]
                                    .map<MenuEntryBase<String>>(
                                        (e) => MenuEntryButton<String>(
                                              childBuilder:
                                                  (TextStyle? style) => Text(
                                                translate(e.$1),
                                                style: style,
                                              ),
                                              proc: () => e.$2(),
                                              padding: EdgeInsets.symmetric(
                                                  horizontal:
                                                      kDesktopMenuPadding.left),
                                              dismissOnClicked: true,
                                            ))
                                    .followedBy([
                                      MenuEntryDivider<String>(),
                                      _requestApprovalMenu(context),
                                    ])
                                    .map((e) => e.build(
                                        context,
                                        const MenuConfig(
                                            commonColor: CustomPopupMenuTheme
                                                .commonColor,
                                            height: CustomPopupMenuTheme.height,
                                            dividerHeight: CustomPopupMenuTheme
                                                .dividerHeight)))
                                    .expand((i) => i)
                                    .toList(),
                                elevation: 8,
                              )
                                  .then((_) {
                                _menuOpen.value = false;
                              });
                            },
                          ));
                    },
                  ),
                ),
              ),
            ],
          ),
          _buildModeInfoStrip(context),
        ],
      ),
    );
  }
}
