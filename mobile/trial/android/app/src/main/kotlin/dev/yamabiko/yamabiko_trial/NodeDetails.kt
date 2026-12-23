package dev.yamabiko.yamabiko_trial

import android.content.ClipboardManager
import android.content.Context
import android.widget.Toast
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation

@Composable
internal fun NodeDetails(route: String, p: Panel, send: Send) {
    val detail = Panel(p.map("nodeDetails"))
    val focus = LocalFocusManager.current
    key(route) {
        // Sending is asynchronous. Don't unlock on a stats/latency refresh.
        var pending by remember(detail.int("revision")) { mutableStateOf(false) }
        val busy = pending || detail.yes("busy")
        val submit: Send = { action, data ->
            if (!pending && !detail.yes("busy")) {
                focus.clearFocus()
                pending = true
                send(action, data)
            }
        }
        Box(Modifier.fillMaxSize().imePadding()) {
            when (route) {
                "import" -> ImportLink(detail, busy, submit)
                "sub" -> SubscriptionForm(detail, busy, submit)
                "add",
                "edit" ->
                    if (detail.yes("missing")) {
                        Sheet {
                            Label("节点已不存在")
                            Action("返回节点列表") { send("back", null) }
                        }
                    } else {
                        NodeForm(detail, busy, submit, editing = route == "edit")
                    }
            }
        }
    }
}

@Composable
private fun Note(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = LocalContentColor.current.copy(alpha = .76f),
    )
}

@Composable
private fun PasteButton(enabled: Boolean, paste: (String) -> Unit) {
    val context = LocalContext.current
    TextButton(
        enabled = enabled,
        onClick = {
            val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val text =
                manager.primaryClip
                    ?.takeIf { it.itemCount > 0 }
                    ?.getItemAt(0)
                    ?.text
                    ?.toString()
                    ?.trim()
                    .orEmpty()
            if (text.isBlank()) Toast.makeText(context, "剪贴板没有文本", Toast.LENGTH_SHORT).show()
            else paste(text)
        },
    ) {
        Text("从剪贴板粘贴")
    }
}

@Composable
private fun NodeField(
    label: String,
    value: String,
    hint: String,
    type: KeyboardType = KeyboardType.Text,
    error: String? = null,
    enabled: Boolean = true,
    change: (String) -> Unit,
) {
    var reveal by remember { mutableStateOf(false) }
    val secret = type == KeyboardType.Password
    OutlinedTextField(
        shape = fieldShape(),
        value = value,
        onValueChange = change,
        modifier = Modifier.fillMaxWidth(),
        label = { Text(label) },
        placeholder = { Text(hint) },
        singleLine = true,
        enabled = enabled,
        isError = error != null,
        supportingText =
            if (error == null) null
            else {
                { Text(error) }
            },
        keyboardOptions = KeyboardOptions(keyboardType = type, autoCorrectEnabled = false),
        visualTransformation =
            if (secret && !reveal) PasswordVisualTransformation() else VisualTransformation.None,
        trailingIcon =
            if (!secret) null
            else {
                {
                    TextButton(onClick = { reveal = !reveal }) { Text(if (reveal) "隐藏" else "显示") }
                }
            },
    )
}

@Composable
private fun ImportLink(detail: Panel, busy: Boolean, submit: Send) {
    // Keep link/key material out of saveable state and the snapshot channel.
    var link by remember { mutableStateOf("") }
    var name by remember { mutableStateOf("") }
    var manual by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val raw = link.trim()
    if (manual) {
        NodeForm(
            detail,
            busy,
            submit,
            initialServer = raw,
            initialName = name,
            cancelImport = { manual = false },
        )
        return
    }
    val bare = raw.isNotEmpty() && !raw.contains("://")
    var checked by remember(raw) { mutableStateOf(false) }
    val invalid =
        bare &&
            (raw.lastIndexOf(':') <= 0 ||
                (raw.substringAfterLast(':').toIntOrNull() ?: 0) !in 1..65535)
    Stack {
        Sheet {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) { Label("节点链接") }
                PasteButton(!busy) { link = it }
            }
            OutlinedTextField(
                shape = fieldShape(),
                value = link,
                onValueChange = { link = it },
                modifier = Modifier.fillMaxWidth(),
                minLines = 3,
                maxLines = 5,
                isError = checked && invalid,
                placeholder = { Text("tsubasa://… 或 主机:端口") },
                keyboardOptions =
                    KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
            )
            if (checked && invalid)
                Text("请检查主机与端口（1–65535）", color = MaterialTheme.colorScheme.error)
            else Note("支持 tsubasa://密钥@主机:端口?obfs=quic&hop=15000-15999&sni=域名#名称。仅填写地址时，下一步补充连接密钥。")
            NodeField("备注名称（可选）", name, "留空自动读取链接中的名称") { name = it }
        }
        Action(if (bare) "下一步：填写密钥" else "导入", raw.isNotEmpty() && !busy) {
            if (invalid) checked = true
            else if (bare) {
                focus.clearFocus()
                manual = true
            } else submit("node.import", mapOf("link" to raw, "name" to name))
        }
    }
}

@Composable
private fun SubscriptionForm(detail: Panel, busy: Boolean, submit: Send) {
    var url by remember { mutableStateOf("") }
    val saved = detail.yes("saved")
    Stack {
        Sheet {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) { Label("订阅链接") }
                PasteButton(!busy) { url = it }
            }
            NodeField(
                if (saved) "留空使用已保存的链接" else "订阅地址",
                url,
                "https://…",
                KeyboardType.Uri,
                enabled = !busy,
            ) {
                url = it
            }
            if (saved)
                TextButton(onClick = { submit("node.copySubscription", null) }, enabled = !busy) {
                    Text("复制已保存的链接（含凭据）")
                }
            Note("支持纯文本或 Base64 编码的 tsubasa:// 节点列表。更新将替换上次订阅的节点，保留手动添加的节点。")
        }
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        Action(
            if (busy) "处理中…" else if (url.isBlank() && saved) "更新订阅" else "保存并更新",
            !busy && (saved || url.isNotBlank()),
        ) {
            submit("node.subscribe", url)
        }
        Sheet {
            Label("来自订阅：${detail.int("count")} 个节点（共 ${detail.int("total")} 个）")
            Note("上次更新：${detail.text("updated").ifBlank { "—" }}")
        }
    }
}

@Composable
private fun NodeForm(
    detail: Panel,
    busy: Boolean,
    submit: Send,
    editing: Boolean = false,
    initialServer: String = detail.text("server"),
    initialName: String = detail.text("name"),
    cancelImport: (() -> Unit)? = null,
) {
    var name by remember { mutableStateOf(initialName) }
    var server by remember { mutableStateOf(initialServer) }
    var password by remember { mutableStateOf("") }
    var advanced by remember { mutableStateOf(false) }
    var chrome by remember { mutableStateOf(detail.yes("chrome")) }
    var obfs by remember { mutableStateOf(detail.text("obfs").ifBlank { "quic" }) }
    var transport by remember { mutableStateOf(detail.text("transport").ifBlank { "auto" }) }
    var paths by remember { mutableIntStateOf(if (editing) detail.int("paths") else 4) }
    var hop by remember {
        mutableStateOf(if (editing || cancelImport != null) detail.text("hop") else "15000-15999")
    }
    var sni by remember { mutableStateOf(detail.text("sni")) }
    var tun by remember { mutableStateOf(detail.text("tun")) }
    val needsSni = chrome && sni.isBlank()
    Stack {
        Sheet {
            Label("基本配置")
            NodeField("节点名称（可选）", name, "留空使用主机名") { name = it }
            NodeField("服务器地址", server, "主机:端口 或 [IPv6]:端口", KeyboardType.Uri) { server = it }
            NodeField("连接密钥", password, "请输入密钥", KeyboardType.Password) { password = it }
            if (detail.yes("hasKey")) Note("已保存连接密钥，留空保持不变。")
        }
        Sheet {
            Entry("高级网络选项", if (advanced) "收起" else "展开 · ${transport.uppercase()} · $paths 路并发") {
                advanced = !advanced
            }
            if (advanced) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Chrome 握手伪装", Modifier.weight(1f))
                    Toggle(chrome) { chrome = it }
                }
                if (!chrome) {
                    Label("伪装协议")
                    Choices(mapOf("quic" to "QUIC", "tls" to "TLS", "none" to "关闭"), obfs) {
                        obfs = it
                    }
                }
                Label("传输策略")
                Choices(mapOf("auto" to "自动", "udp" to "UDP", "tcp" to "TCP"), transport) {
                    transport = it
                }
                if (transport == "auto") Note("自动模式优先使用 UDP。")
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("多路径并发：$paths 路", Modifier.weight(1f))
                    IconButton(
                        onClick = { paths-- },
                        enabled = paths > 1,
                        modifier = Modifier.semantics { contentDescription = "减少并发路径" },
                    ) {
                        Text("−", style = MaterialTheme.typography.headlineSmall)
                    }
                    IconButton(
                        onClick = { paths++ },
                        enabled = paths < 8,
                        modifier = Modifier.semantics { contentDescription = "增加并发路径" },
                    ) {
                        Text("+", style = MaterialTheme.typography.headlineSmall)
                    }
                }
                NodeField("端口跳跃", hop, "如 15000-15999，留空关闭") { hop = it }
                NodeField(
                    "TLS 域名（SNI）",
                    sni,
                    "用于 TCP 回落校验",
                    KeyboardType.Uri,
                    error = if (needsSni) "Chrome 握手需要填写域名" else null,
                ) {
                    sni = it
                }
                NodeField("内网地址", tun, "留空自动分配", KeyboardType.Uri) { tun = it }
            }
        }
        Action(if (busy) "保存中…" else "保存", !busy) {
            if (needsSni) advanced = true
            submit(
                if (editing) "node.edit" else "node.add",
                mapOf(
                    "name" to name,
                    "server" to server,
                    "password" to password,
                    "chrome" to chrome,
                    "obfs" to obfs,
                    "transport" to transport,
                    "paths" to paths,
                    "hop" to hop,
                    "sni" to sni,
                    "tun" to tun,
                ),
            )
        }
        if (cancelImport != null)
            TextButton(onClick = cancelImport, enabled = !busy) { Text("返回修改链接") }
    }
}
