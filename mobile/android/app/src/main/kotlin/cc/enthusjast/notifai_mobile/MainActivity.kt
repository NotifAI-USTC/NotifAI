package cc.enthusjast.notifai_mobile

import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
import android.net.Uri
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val desktop = DesktopBridge(this)

    override fun onCreate(savedInstanceState: Bundle?) {
        if (desktop.receive(intent, savedInstanceState == null)) setIntent(Intent(Intent.ACTION_MAIN))
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        if (!desktop.receive(intent, true)) super.onNewIntent(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        desktop.detach()
        super.cleanUpFlutterEngine(flutterEngine)
    }
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        desktop.attach(flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "notifai/oidc")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openCustomTab" -> result.success(
                        call.arguments<String>()?.let { openCustomTab(Uri.parse(it)) } ?: false
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private fun openCustomTab(uri: Uri): Boolean {
        val browser = CustomTabsClient.getPackageName(this, emptyList()) ?: return false
        val tab = CustomTabsIntent.Builder()
            .setColorScheme(CustomTabsIntent.COLOR_SCHEME_SYSTEM)
            .setShowTitle(true)
            .setShareState(CustomTabsIntent.SHARE_STATE_OFF)
            .build()
        tab.intent.setPackage(browser)
        return try {
            tab.launchUrl(this, uri)
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }
}
