package com.github.lingyan000.fluxdo

import android.content.Context
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class AndroidSecretStoreChannelTest {
    private val rawPrefix = "${AndroidSecretStoreChannel.DEFAULT_KEY_PREFIX}_"

    @Test
    fun listAndDeleteScopeWithoutTouchingSiblingScopesOrMarkers() {
        val context = RuntimeEnvironment.getApplication()
        val prefs = context.getSharedPreferences(
            AndroidSecretStoreChannel.DEFAULT_PREFS_NAME,
            Context.MODE_PRIVATE,
        )
        prefs.edit()
            .clear()
            .putString("${rawPrefix}fluxdo:metaverse_orders%3Ashop.a:device:v1:1", "cipher1")
            .putString("${rawPrefix}fluxdo:metaverse_orders%3Ashop.a:device:v1:2", "cipher2")
            .putString("${rawPrefix}fluxdo:metaverse_orders%3Ashop.b:device:v1:1", "cipher3")
            .putString("${rawPrefix}fluxdo:network:device:v1:tls_ticket", "cipher4")
            .putString("FlutterSecureSAlgorithmKey", "RSA_ECB_OAEPwithSHA_256andMGF1Padding")
            .commit()

        val listed = AndroidSecretStoreChannel.listKeys(
            context,
            prefix = "fluxdo:metaverse_orders%3Ashop.a:device:",
        ).sorted()
        assertEquals(
            listOf(
                "fluxdo:metaverse_orders%3Ashop.a:device:v1:1",
                "fluxdo:metaverse_orders%3Ashop.a:device:v1:2",
            ),
            listed,
        )

        val removed = AndroidSecretStoreChannel.deleteByPrefix(
            context,
            prefix = "fluxdo:metaverse_orders%3Ashop.a:device:",
        )
        assertEquals(2, removed)
        assertTrue(
            AndroidSecretStoreChannel.listKeys(
                context,
                prefix = "fluxdo:metaverse_orders%3Ashop.a:device:",
            ).isEmpty(),
        )
        assertTrue(prefs.contains("${rawPrefix}fluxdo:metaverse_orders%3Ashop.b:device:v1:1"))
        assertTrue(prefs.contains("${rawPrefix}fluxdo:network:device:v1:tls_ticket"))
        assertTrue(prefs.contains("FlutterSecureSAlgorithmKey"))
    }

    @Test
    fun deleteKeysRemovesOnlySpecifiedKeys() {
        val context = RuntimeEnvironment.getApplication()
        val prefs = context.getSharedPreferences(
            AndroidSecretStoreChannel.DEFAULT_PREFS_NAME,
            Context.MODE_PRIVATE,
        )
        prefs.edit()
            .clear()
            .putString("${rawPrefix}k1", "v1")
            .putString("${rawPrefix}k2", "v2")
            .putString("${rawPrefix}k3", "v3")
            .commit()

        val removed = AndroidSecretStoreChannel.deleteKeys(
            context,
            keys = listOf("k1", "k3", "missing"),
        )
        assertEquals(2, removed)
        assertFalse(prefs.contains("${rawPrefix}k1"))
        assertTrue(prefs.contains("${rawPrefix}k2"))
        assertFalse(prefs.contains("${rawPrefix}k3"))
    }

    @Test
    fun resetCorruptedStorageClearsAllPrefsEvenIfOneAliasFails() {
        val context = RuntimeEnvironment.getApplication()
        val prefsNames = listOf(
            AndroidSecretStoreChannel.DEFAULT_PREFS_NAME,
            "FlutterSecureKeyStorage",
            "FlutterSecureStorageConfiguration",
            "FlutterSecureStorageConfiguration:${AndroidSecretStoreChannel.DEFAULT_PREFS_NAME}",
        )
        for (name in prefsNames) {
            context.getSharedPreferences(name, Context.MODE_PRIVATE)
                .edit()
                .putString("sample", "value")
                .commit()
        }

        val attemptedAliases = mutableListOf<String>()
        val summary = AndroidSecretStoreChannel.resetCorruptedStorage(
            context,
            deleteKeystoreAlias = { alias ->
                attemptedAliases.add(alias)
                if (alias.endsWith("OAEP")) {
                    throw RuntimeException("Simulated KeyStore error")
                }
                true
            },
        )

        assertEquals(2, attemptedAliases.size)
        for (name in prefsNames) {
            assertTrue(context.getSharedPreferences(name, Context.MODE_PRIVATE).all.isEmpty())
        }
        @Suppress("UNCHECKED_CAST")
        val cleared = summary["clearedPrefs"] as List<String>
        assertEquals(prefsNames, cleared)
        @Suppress("UNCHECKED_CAST")
        val deleted = summary["deletedAliases"] as List<String>
        assertEquals(1, deleted.size)
        @Suppress("UNCHECKED_CAST")
        val errors = summary["keystoreErrors"] as List<String>
        assertEquals(1, errors.size)
    }
}
