import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtCore
import Lurviko.Backend
import Lurviko.App

// Start page of sftp:// without a server: connect form, saved servers,
// servers from the SSH configuration, recent connections, SSH servers found
// on the local network and hosts already trusted in known_hosts.
Item {
    id: page
    objectName: "sftpConnections"
    property var lang
    property bool active: false
    // QuickAccessModel.recentLocations: [{ title, location }]
    property var recentLocations: []
    property var textEditMenu: null
    signal openLocation(string url)
    // Entries of the shared navigation history to forget.
    signal removeRecentRequested(var locations)
    readonly property bool tr: lang && lang.language === "tr"
    function t(trText, enText) { return tr ? trText : enText }

    property string errorText: ""
    readonly property var saved: {
        try { return JSON.parse(store.saved) || [] } catch (error) { return [] }
    }
    readonly property var recent: {
        const seen = ({})
        const result = []
        for (const entry of recentLocations || []) {
            const location = String(entry.location || "")
            if (!/^sftp:\/\/[^\/]/i.test(location) || seen[location]) continue
            seen[location] = true
            result.push({ title: location.replace(/^sftp:\/\//i, ""), url: location })
            if (result.length >= 8) break
        }
        return result
    }

    onActiveChanged: if (active) { directory.refresh(); hostField.forceActiveFocus() }

    Settings {
        id: store
        category: "SftpConnections"
        property string saved: "[]"
    }
    SftpDirectory { id: directory; objectName: "sftpDirectory" }

    // { url, error } for typed values; the server field also takes a whole
    // "user@host:port/path".
    function targetFrom(serverText, userText, portText, pathText) {
        const parsed = directory.parseTarget(serverText)
        if (!parsed.valid)
            return { url: "", error: parsed.error || t("Sunucu adresini kontrol et.", "Check the server address.") }
        const user = userText.trim().length ? userText.trim() : parsed.user
        const port = portText.trim().length ? Number(portText) : parsed.port
        const path = pathText.trim().length ? pathText.trim() : parsed.path
        if (path.length && path[0] !== "/")
            return { url: "", error: t("Klasör / ile başlayan tam bir yol olmalı.", "The folder must be a full path starting with /.") }
        const url = directory.buildUrl(parsed.host, user, port, path)
        return { url: url, error: url.length ? "" : t("Kullanıcı adını, portu ve klasörü kontrol et.", "Check the user name, port and folder.") }
    }
    function connectFromForm() {
        const target = targetFrom(hostField.text, userField.text, portField.text, pathField.text)
        errorText = target.error
        if (target.url.length) page.openLocation(target.url)
    }
    function formUrl() {
        return targetFrom(hostField.text, userField.text, portField.text, pathField.text).url
    }
    function saveCurrent() {
        const url = formUrl()
        if (!url.length) {
            errorText = t("Kaydetmek için geçerli bir sunucu gir.", "Enter a valid server to save it.")
            return
        }
        const list = saved.filter(function(entry) { return entry.url !== url })
        list.unshift({ name: nameField.text.trim().length ? nameField.text.trim() : url.replace(/^sftp:\/\//, ""), url: url })
        store.saved = JSON.stringify(list.slice(0, 50))
        nameField.text = ""
        errorText = ""
    }
    function removeSaved(url) {
        store.saved = JSON.stringify(saved.filter(function(entry) { return entry.url !== url }))
    }
    // Returns "" or why the entry could not be changed.
    function updateSaved(oldUrl, name, url) {
        if (url !== oldUrl && saved.some(function(entry) { return entry.url === url }))
            return t("Bu sunucu zaten kayıtlı.", "This server is already saved.")
        store.saved = JSON.stringify(saved.map(function(entry) {
            return entry.url !== oldUrl ? entry
                : { name: name.trim().length ? name.trim() : url.replace(/^sftp:\/\//, ""), url: url }
        }))
        return ""
    }
    function clearRecent() {
        // Also the ones beyond the eight tiles shown here.
        removeRecentRequested((recentLocations || []).map(function(entry) { return String(entry.location || "") })
            .filter(function(location) { return /^sftp:\/\/[^\/]/i.test(location) }))
    }
    function confirmRemoveSaved(entry) {
        confirmDialog.ask(t("Kayıtlı sunucu silinsin mi?", "Remove the saved server?"), entry.name,
                          t("Sil", "Remove"), function() { page.removeSaved(entry.url); return "" })
    }
    function confirmRemoveConfig(entry) {
        confirmDialog.ask(t("SSH yapılandırmasından silinsin mi?", "Remove from the SSH configuration?"),
                          t("“%1” ~/.ssh/config dosyasından silinecek. Terminalde “ssh %1” komutu da bu ayarları kullanamaz. Dosyanın önceki hâli ~/.ssh içinde .lurviko.bak olarak saklanır.",
                            "“%1” will be removed from ~/.ssh/config. The command “ssh %1” in a terminal loses these settings too. The previous file is kept in ~/.ssh as .lurviko.bak.").replace(/%1/g, entry.alias),
                          t("Sil", "Remove"), function() { return directory.removeConfigHost(entry.alias) })
    }
    function confirmRemoveKnown(entries) {
        confirmDialog.ask(entries.length > 1 ? t("Listedeki sunucular unutulsun mu?", "Forget the listed servers?")
                                             : t("Sunucu unutulsun mu?", "Forget this server?"),
                          (entries.length > 1 ? t("%1 sunucunun", "The trusted keys of %1 servers").replace("%1", entries.length)
                                              : t("“%1” sunucusunun", "The trusted key of “%1”").replace("%1", entries[0].host))
                          + t(" güvenilen anahtarı ~/.ssh/known_hosts dosyasından silinecek. Yeniden bağlanırken sunucuyu onaylaman istenir.",
                              " will be removed from ~/.ssh/known_hosts. You will be asked to confirm the server when connecting again."),
                          t("Sil", "Remove"), function() { return directory.removeKnownHosts(entries) })
    }
    function fillFrom(url) {
        const parsed = directory.parseTarget(url)
        if (!parsed.valid) return
        hostField.text = parsed.host
        userField.text = parsed.user
        portField.text = parsed.port === 22 ? "" : String(parsed.port)
        pathField.text = parsed.path
    }

    component ServerTile: GButton {
        id: tile
        property string title: ""
        property string subtitle: ""
        property string url: ""
        property string iconName: "network.svg"
        property bool editable: false
        property bool removable: false
        signal editRequested()
        signal removeRequested()
        implicitWidth: 236
        implicitHeight: 58
        onClicked: page.openLocation(url)
        GToolTip { text: tile.url; visible: tile.hovered && !editButton.hovered && !removeButton.hovered }
        background: Rectangle {
            radius: 12
            color: tile.hovered ? AppTheme.surfaceHover : AppTheme.surface
            border.color: tile.hovered ? AppTheme.accentBorder : AppTheme.border
        }
        contentItem: RowLayout {
            spacing: 10
            CrispIcon { Layout.preferredWidth: 26; Layout.preferredHeight: 26; source: AppTheme.icon(tile.iconName) }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1
                GText { Layout.fillWidth: true; text: tile.title; textFormat: Text.PlainText; elide: Text.ElideRight
                        basePixelSize: 12; baseFontWeight: Font.DemiBold; baseColor: AppTheme.text }
                GText { Layout.fillWidth: true; text: tile.subtitle; textFormat: Text.PlainText; elide: Text.ElideMiddle
                        basePixelSize: 10; baseColor: AppTheme.textMuted }
            }
            RowLayout {
                visible: tile.editable || tile.removable
                spacing: 0
                TileAction {
                    id: editButton
                    objectName: "sftpTileEdit"
                    visible: tile.editable
                    icon.source: AppTheme.icon("edit.svg")
                    label: page.t("Düzenle", "Edit")
                    onClicked: tile.editRequested()
                }
                TileAction {
                    id: removeButton
                    objectName: "sftpTileRemove"
                    visible: tile.removable
                    icon.source: AppTheme.icon("delete.svg")
                    label: page.t("Sil", "Remove")
                    onClicked: tile.removeRequested()
                }
            }
        }
    }

    component TileAction: GToolButton {
        id: action
        property string label: ""
        implicitWidth: 26; implicitHeight: 26
        icon.width: 14; icon.height: 14
        opacity: hovered || activeFocus ? 1 : 0.6
        Accessible.name: label
        GToolTip { text: action.label }
    }

    component Section: ColumnLayout {
        id: section
        property string title: ""
        property string note: ""
        property string actionText: ""
        property string actionName: ""
        signal actionTriggered()
        default property alias tiles: flow.data
        Layout.fillWidth: true
        spacing: 8
        RowLayout {
            Layout.fillWidth: true
            GText { text: section.title; basePixelSize: 13; baseFontWeight: Font.DemiBold; baseColor: AppTheme.text }
            GText { Layout.fillWidth: !sectionAction.visible; text: section.note; visible: text.length > 0 || !sectionAction.visible
                    basePixelSize: 10; baseColor: AppTheme.textMuted; elide: Text.ElideRight }
            GModalButton {
                id: sectionAction
                objectName: section.actionName
                visible: section.actionText.length > 0
                flat: true
                implicitHeight: 26
                leftPadding: 10; rightPadding: 10
                text: section.actionText
                onClicked: section.actionTriggered()
            }
            Item { Layout.fillWidth: true; visible: sectionAction.visible }
        }
        Flow { id: flow; Layout.fillWidth: true; spacing: 8 }
    }

    ScrollView {
        id: scroller
        objectName: "sftpScroller"
        anchors.fill: parent
        clip: true
        contentWidth: availableWidth

        ColumnLayout {
            width: scroller.availableWidth
            spacing: 18

            // --- Connect form ---------------------------------------------
            Rectangle {
                Layout.fillWidth: true
                Layout.topMargin: 6
                Layout.preferredHeight: form.implicitHeight + 32
                radius: 16
                color: AppTheme.surfaceRaised
                border.color: AppTheme.border

                ColumnLayout {
                    id: form
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 16
                    spacing: 12

                    RowLayout {
                        spacing: 12
                        Rectangle {
                            Layout.preferredWidth: 42; Layout.preferredHeight: 42; radius: 12
                            color: AppTheme.accentSoft; border.color: AppTheme.accentBorder
                            CrispIcon { anchors.centerIn: parent; width: 24; height: 24; source: AppTheme.icon("network.svg") }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            GText { text: page.t("SFTP sunucusuna bağlan", "Connect to an SFTP server")
                                    basePixelSize: 15; baseFontWeight: Font.DemiBold; baseColor: AppTheme.text }
                            GText {
                                Layout.fillWidth: true
                                text: page.t("SSH üzerinden şifreli dosya erişimi. Parola veya anahtar parolası bağlanırken sorulur; SSH anahtarların ve ~/.ssh/config ayarların kullanılır.",
                                             "Encrypted file access over SSH. The password or key passphrase is asked when connecting; your SSH keys and ~/.ssh/config are used.")
                                wrapMode: Text.Wrap; basePixelSize: 11; baseColor: AppTheme.textMuted
                            }
                        }
                    }

                    GridLayout {
                        Layout.fillWidth: true
                        columns: width > 620 ? 4 : 2
                        columnSpacing: 10
                        rowSpacing: 8
                        GText { text: page.t("Sunucu", "Server"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                        GTextField {
                            id: hostField
                            objectName: "sftpHostField"
                            Layout.fillWidth: true
                            Layout.columnSpan: parent.columns === 4 ? 3 : 1
                            placeholderText: page.t("sunucu.ornek.com · 192.168.1.10 · kullanici@sunucu:2222/yol",
                                                    "server.example.com · 192.168.1.10 · user@server:2222/path")
                            selectByMouse: true
                            onAccepted: page.connectFromForm()
                            onTextChanged: page.errorText = ""
                            EditorContextMenu { menu: page.textEditMenu }
                        }
                        GText { text: page.t("Kullanıcı", "User"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                        GTextField {
                            id: userField
                            objectName: "sftpUserField"
                            Layout.fillWidth: true
                            placeholderText: directory.localUser + page.t(" (varsayılan)", " (default)")
                            selectByMouse: true
                            onAccepted: page.connectFromForm()
                            EditorContextMenu { menu: page.textEditMenu }
                        }
                        GText { text: page.t("Port", "Port"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                        GTextField {
                            id: portField
                            objectName: "sftpPortField"
                            Layout.preferredWidth: 110
                            placeholderText: "22"
                            validator: IntValidator { bottom: 1; top: 65535 }
                            selectByMouse: true
                            onAccepted: page.connectFromForm()
                        }
                        GText { text: page.t("Klasör", "Folder"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                        GTextField {
                            id: pathField
                            objectName: "sftpPathField"
                            Layout.fillWidth: true
                            Layout.columnSpan: parent.columns === 4 ? 3 : 1
                            placeholderText: page.t("İsteğe bağlı, ör. /srv/paylasim · boşsa ev klasörü açılır",
                                                    "Optional, e.g. /srv/share · empty opens the home folder")
                            selectByMouse: true
                            onAccepted: page.connectFromForm()
                            EditorContextMenu { menu: page.textEditMenu }
                        }
                    }

                    GText {
                        Layout.fillWidth: true
                        visible: page.errorText.length > 0
                        text: page.errorText
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        baseColor: AppTheme.danger
                        basePixelSize: 11
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        GTextField {
                            id: nameField
                            objectName: "sftpSaveName"
                            Layout.preferredWidth: 220
                            placeholderText: page.t("Kayıt adı (isteğe bağlı)", "Name to save (optional)")
                            selectByMouse: true
                        }
                        GModalButton {
                            objectName: "sftpSave"
                            text: page.t("Kaydet", "Save")
                            enabled: hostField.text.trim().length > 0
                            onClicked: page.saveCurrent()
                        }
                        Item { Layout.fillWidth: true }
                        GText {
                            text: page.formUrl()
                            textFormat: Text.PlainText
                            baseColor: AppTheme.textFaint
                            basePixelSize: 10
                            elide: Text.ElideMiddle
                            Layout.maximumWidth: 280
                        }
                        GModalButton {
                            objectName: "sftpConnect"
                            primary: true
                            text: page.t("Bağlan", "Connect")
                            enabled: hostField.text.trim().length > 0
                            onClicked: page.connectFromForm()
                        }
                    }
                }
            }

            Section {
                visible: page.saved.length > 0
                title: page.t("Kayıtlı sunucular", "Saved servers")
                Repeater {
                    model: page.saved
                    delegate: ServerTile {
                        required property var modelData
                        objectName: "sftpSavedTile"
                        title: modelData.name
                        subtitle: modelData.url.replace(/^sftp:\/\//, "")
                        url: modelData.url
                        iconName: "favorite.svg"
                        editable: true
                        removable: true
                        onEditRequested: editDialog.openForSaved(modelData)
                        onRemoveRequested: page.confirmRemoveSaved(modelData)
                    }
                }
            }

            Section {
                visible: directory.configHosts.length > 0
                title: page.t("SSH yapılandırması", "SSH configuration")
                note: "~/.ssh/config"
                Repeater {
                    model: directory.configHosts
                    delegate: ServerTile {
                        required property var modelData
                        objectName: "sftpConfigTile"
                        title: modelData.alias
                        subtitle: (modelData.user ? modelData.user + "@" : "") + modelData.hostName
                                  + (modelData.port !== 22 ? ":" + modelData.port : "")
                        url: modelData.url
                        iconName: "settings.svg"
                        editable: true
                        removable: true
                        onEditRequested: editDialog.openForConfig(modelData)
                        onRemoveRequested: page.confirmRemoveConfig(modelData)
                    }
                }
            }

            Section {
                visible: page.recent.length > 0
                title: page.t("Son bağlantılar", "Recent connections")
                actionText: page.t("Tümünü temizle", "Clear all")
                actionName: "sftpClearRecent"
                onActionTriggered: page.clearRecent()
                Repeater {
                    model: page.recent
                    delegate: ServerTile {
                        required property var modelData
                        objectName: "sftpRecentTile"
                        title: modelData.title.split("/")[0]
                        subtitle: modelData.title
                        url: modelData.url
                        iconName: "history.svg"
                        removable: true
                        onRemoveRequested: page.removeRecentRequested([modelData.url])
                    }
                }
            }

            Section {
                title: page.t("Yerel ağdaki SSH sunucuları", "SSH servers on the local network")
                note: directory.discovering ? page.t("Aranıyor…", "Searching…")
                    : directory.discoveryError.length ? directory.discoveryError
                    : directory.discovered.length === 0 ? page.t("Duyuru yapan sunucu bulunamadı.", "No server announced itself.")
                    : ""
                Repeater {
                    model: directory.discovered
                    delegate: ServerTile {
                        required property var modelData
                        objectName: "sftpDiscoveredTile"
                        title: modelData.name
                        subtitle: modelData.host + (modelData.port !== 22 ? ":" + modelData.port : "")
                                  + (modelData.address ? " · " + modelData.address : "")
                        url: modelData.url
                    }
                }
                GModalButton {
                    text: page.t("Yeniden tara", "Search again")
                    enabled: !directory.discovering
                    onClicked: directory.discover()
                }
            }

            Section {
                visible: directory.knownHosts.length > 0
                title: page.t("Daha önce bağlanılan sunucular", "Previously trusted servers")
                note: "~/.ssh/known_hosts"
                actionText: page.t("Tümünü temizle", "Clear all")
                actionName: "sftpClearKnown"
                onActionTriggered: page.confirmRemoveKnown(directory.knownHosts)
                Repeater {
                    model: directory.knownHosts
                    delegate: ServerTile {
                        required property var modelData
                        objectName: "sftpKnownTile"
                        title: modelData.host
                        subtitle: modelData.port !== 22 ? page.t("port ", "port ") + modelData.port : "SSH"
                        url: modelData.url
                        iconName: "lock.svg"
                        removable: true
                        onRemoveRequested: page.confirmRemoveKnown([modelData])
                    }
                }
            }

            Item { Layout.preferredHeight: 8 }
        }
    }

    GModalPopup {
        id: confirmDialog
        objectName: "sftpConfirmDialog"
        property string title: ""
        property string message: ""
        property string acceptText: ""
        property string failure: ""
        // Returns "" when done, otherwise the reason it failed.
        property var action: null
        function ask(title, message, acceptText, action) {
            confirmDialog.title = title
            confirmDialog.message = message
            confirmDialog.acceptText = acceptText
            confirmDialog.action = action
            failure = ""
            open()
        }
        function accept() {
            failure = action ? action() : ""
            if (!failure.length) close()
        }
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(440, parent ? parent.width - 24 : 440)
        onOpened: confirmCancel.forceActiveFocus()
        onClosed: action = null
        contentItem: ColumnLayout {
            spacing: 14
            GModalHeader {
                title: confirmDialog.title
                iconSource: AppTheme.icon("delete.svg")
                closeToolTip: page.t("Kapat", "Close")
                onCloseRequested: confirmDialog.close()
            }
            GText {
                Layout.fillWidth: true
                text: confirmDialog.message
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                basePixelSize: 12
                baseColor: AppTheme.textMuted
            }
            GText {
                Layout.fillWidth: true
                objectName: "sftpConfirmError"
                visible: text.length > 0
                text: confirmDialog.failure
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                basePixelSize: 11
                baseColor: AppTheme.danger
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton {
                    id: confirmCancel
                    text: page.t("Vazgeç", "Cancel")
                    onClicked: confirmDialog.close()
                }
                GModalButton {
                    objectName: "sftpConfirmAccept"
                    danger: true
                    text: confirmDialog.acceptText
                    onClicked: confirmDialog.accept()
                }
            }
        }
    }

    GModalPopup {
        id: editDialog
        objectName: "sftpEditDialog"
        // The entry being edited: a saved server or one from ~/.ssh/config.
        property var entry: null
        property bool config: false
        property string failure: ""
        function openForSaved(savedEntry) {
            const parsed = directory.parseTarget(savedEntry.url)
            config = false
            entry = savedEntry
            fill(savedEntry.name, parsed.host, parsed.user, parsed.port, parsed.path)
        }
        function openForConfig(configEntry) {
            config = true
            entry = configEntry
            fill(configEntry.alias, configEntry.hostName, configEntry.user || "", configEntry.port, "")
        }
        function fill(name, host, user, port, path) {
            editName.text = name
            editHost.text = host
            editUser.text = user
            editPort.text = port === 22 ? "" : String(port)
            editPath.text = path
            failure = ""
            open()
        }
        function save() {
            if (config) {
                failure = directory.updateConfigHost(entry.alias, editName.text, editHost.text, editUser.text,
                                                     editPort.text.length ? Number(editPort.text) : 22)
            } else {
                const target = page.targetFrom(editHost.text, editUser.text, editPort.text, editPath.text)
                failure = target.url.length ? page.updateSaved(entry.url, editName.text, target.url) : target.error
            }
            if (!failure.length) close()
        }
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(480, parent ? parent.width - 24 : 480)
        onOpened: { editName.forceActiveFocus(); editName.selectAll() }
        contentItem: ColumnLayout {
            spacing: 14
            GModalHeader {
                title: page.t("Sunucuyu düzenle", "Edit server")
                subtitle: editDialog.config
                    ? page.t("Değişiklik ~/.ssh/config dosyasına yazılır; terminaldeki ssh komutu da bunu kullanır.",
                             "Changes are written to ~/.ssh/config, which the ssh command uses too.")
                    : ""
                iconSource: AppTheme.icon("edit.svg")
                closeToolTip: page.t("Kapat", "Close")
                onCloseRequested: editDialog.close()
            }
            GridLayout {
                Layout.fillWidth: true
                columns: 2
                columnSpacing: 10
                rowSpacing: 8
                GText { text: page.t("Ad", "Name"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                GTextField {
                    id: editName
                    objectName: "sftpEditName"
                    Layout.fillWidth: true
                    selectByMouse: true
                    onAccepted: editDialog.save()
                    EditorContextMenu { menu: page.textEditMenu }
                }
                GText { text: page.t("Sunucu", "Server"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                GTextField {
                    id: editHost
                    objectName: "sftpEditHost"
                    Layout.fillWidth: true
                    selectByMouse: true
                    onAccepted: editDialog.save()
                    EditorContextMenu { menu: page.textEditMenu }
                }
                GText { text: page.t("Kullanıcı", "User"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                GTextField {
                    id: editUser
                    objectName: "sftpEditUser"
                    Layout.fillWidth: true
                    placeholderText: directory.localUser + page.t(" (varsayılan)", " (default)")
                    selectByMouse: true
                    onAccepted: editDialog.save()
                    EditorContextMenu { menu: page.textEditMenu }
                }
                GText { text: page.t("Port", "Port"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                GTextField {
                    id: editPort
                    objectName: "sftpEditPort"
                    Layout.preferredWidth: 110
                    placeholderText: "22"
                    validator: IntValidator { bottom: 1; top: 65535 }
                    selectByMouse: true
                    onAccepted: editDialog.save()
                }
                GText { visible: !editDialog.config; text: page.t("Klasör", "Folder"); basePixelSize: 11; baseColor: AppTheme.textMuted }
                GTextField {
                    id: editPath
                    objectName: "sftpEditPath"
                    visible: !editDialog.config
                    Layout.fillWidth: true
                    placeholderText: page.t("Boşsa ev klasörü açılır", "Empty opens the home folder")
                    selectByMouse: true
                    onAccepted: editDialog.save()
                    EditorContextMenu { menu: page.textEditMenu }
                }
            }
            GText {
                Layout.fillWidth: true
                objectName: "sftpEditError"
                visible: text.length > 0
                text: editDialog.failure
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                basePixelSize: 11
                baseColor: AppTheme.danger
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                GModalButton { text: page.t("Vazgeç", "Cancel"); onClicked: editDialog.close() }
                GModalButton {
                    objectName: "sftpEditSave"
                    primary: true
                    text: page.t("Kaydet", "Save")
                    enabled: editHost.text.trim().length > 0
                    onClicked: editDialog.save()
                }
            }
        }
    }
}
