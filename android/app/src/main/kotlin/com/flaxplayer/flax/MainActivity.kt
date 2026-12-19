package com.flaxplayer.flax

import android.Manifest
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : AudioServiceActivity(), FlaxEngineHelper.PermissionHandler {

    companion object {
        /** The screen a notification opens, as a route Dart knows. */
        const val EXTRA_OPEN_ROUTE = "com.flaxplayer.flax.OPEN_ROUTE"
    }

    override fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    1001
                )
            }
        }
    }

    override fun requestLocationPermission() {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.ACCESS_FINE_LOCATION),
                1002
            )
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        applyOrientationPolicy(resources.configuration)
        super.onCreate(savedInstanceState)
        FlaxEngineHelper.permissionHandler = this
        // A recreated Activity, or one reopened from recents, gets its old
        // intent again; only a fresh tap should move the app.
        val fromRecents = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !fromRecents) openRequestedRoute(intent)
    }

    private fun openRequestedRoute(intent: Intent) {
        val route = intent.getStringExtra(EXTRA_OPEN_ROUTE) ?: return
        intent.removeExtra(EXTRA_OPEN_ROUTE)
        FlaxEngineHelper.openRoute(route)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // A foldable opening or closing changes the smallest width without
        // recreating the Activity (configChanges covers it), so re-decide here.
        applyOrientationPolicy(newConfig)
    }

    /**
     * Phones are portrait-only; tablets, unfolded foldables and car screens keep
     * whatever orientation the system gives them.
     *
     * This used to be SystemChrome.setPreferredOrientations, awaited in main()
     * before runApp. Android only answers that channel while an Activity is
     * attached, and FlaxApplication starts the engine on every process start —
     * so when Android Auto, a media button or background sync started the
     * process, main() waited forever, and opening the app afterwards attached to
     * an engine that had never drawn a frame. Done here it needs no channel, and
     * it covers every Activity, including one attaching to a running engine.
     */
    private fun applyOrientationPolicy(config: Configuration) {
        val isCar = packageManager.hasSystemFeature(PackageManager.FEATURE_AUTOMOTIVE)
        val isPhone = config.smallestScreenWidthDp in 1 until 600
        val wanted = if (isPhone && !isCar) {
            ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT
        } else {
            ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
        if (requestedOrientation != wanted) {
            requestedOrientation = wanted
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        FlaxEngineHelper.permissionHandler = this
        FlaxEngineHelper.configure(flutterEngine, this)
        FlaxMediaSessionHelper.wrapServiceListener(applicationContext)
        FlaxMediaSessionHelper.activateMediaSession(applicationContext)
    }

    override fun onResume() {
        super.onResume()
        FlaxMediaSessionHelper.activateMediaSession(applicationContext)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        openRequestedRoute(intent)
        FlaxMediaSessionHelper.activateMediaSession(applicationContext)
    }

    override fun onDestroy() {
        if (FlaxEngineHelper.permissionHandler == this) {
            FlaxEngineHelper.permissionHandler = null
        }
        super.onDestroy()
    }
}
