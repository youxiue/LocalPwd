package com.localpwd.local_pwd

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private val channelName = "com.localpwd.local_pwd/secure"
    private var channel: MethodChannel? = null
    private var screenReceiver: BroadcastReceiver? = null

    /// 把原生生命周期事件转发到 Dart 侧诊断日志（生命周期风暴发生在原生层，Dart 观察不到）
    private fun diag(state: String) {
        try {
            channel?.invokeMethod("nativeLifecycle", state)
        } catch (_: Exception) {
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        diag("onCreate")
    }

    override fun onStart() {
        super.onStart()
        diag("onStart")
    }

    override fun onResume() {
        super.onResume()
        diag("onResume")
    }

    override fun onPause() {
        diag("onPause")
        super.onPause()
    }

    override fun onStop() {
        diag("onStop")
        super.onStop()
    }

    override fun onRestart() {
        super.onRestart()
        diag("onRestart")
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecureFlag" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        registerScreenLockReceiver()
    }

    /// 动态注册锁屏广播接收器（ACTION_SCREEN_OFF 不能静态声明）
    private fun registerScreenLockReceiver() {
        if (screenReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == Intent.ACTION_SCREEN_OFF) {
                    channel?.invokeMethod("onScreenLocked", null)
                }
            }
        }
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
        screenReceiver = receiver
    }

    override fun onDestroy() {
        diag("onDestroy")
        screenReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {
            }
        }
        screenReceiver = null
        channel = null
        super.onDestroy()
    }
}
