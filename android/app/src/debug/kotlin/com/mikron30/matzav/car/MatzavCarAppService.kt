package com.mikron30.matzav.car

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.telecom.TelecomManager
import androidx.car.app.CarAppService
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.constraints.ConstraintManager
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.validation.HostValidator
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import com.google.firebase.Timestamp
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.DocumentSnapshot
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.ListenerRegistration
import com.google.firebase.firestore.MetadataChanges

/**
 * Experimental calling companion for the Desktop Head Unit.
 * Uses the existing signed-in Firebase session and the existing system phone
 * calling permission, never stores contact details independently or writes
 * Firestore. This is NOT a production-ready Telecom calling integration.
 */
class MatzavCarAppService : CarAppService() {
    // Even in debug, do not accept arbitrary hosts when showing real contacts.
    override fun createHostValidator(): HostValidator =
        HostValidator.Builder(applicationContext)
            .addAllowedHosts(androidx.car.app.R.array.hosts_allowlist_sample)
            .build()

    override fun onCreateSession(): Session = object : Session() {
        override fun onCreateScreen(intent: Intent): Screen = ContactsCarScreen(carContext)
    }
}

private data class Friend(
    val id: String,
    val uid: String?,
    val name: String,
    val number: String?,
)

private class ContactsCarScreen(context: CarContext) : Screen(context), DefaultLifecycleObserver {
    private val main = Handler(Looper.getMainLooper())
    private var auth: FirebaseAuth? = null
    private var authListener: FirebaseAuth.AuthStateListener? = null
    private var friendsRegistration: ListenerRegistration? = null
    private val profileRegistrations = mutableListOf<ListenerRegistration>()
    private val profiles = mutableMapOf<String, Map<String, Any>>()
    private var friends = emptyList<Friend>()
    private var ownerUid: String? = null
    private var online = false
    private var loading = true
    private var active = false
    private var generation = 0L
    private var profileGeneration = 0L
    private var message = "טוען חברים…"
    private var page = 0
    private val ticker = object : Runnable {
        override fun run() {
            if (active) {
                invalidate() // expired timers, no additional network requests
                main.postDelayed(this, 30_000)
            }
        }
    }

    init { lifecycle.addObserver(this) }

    override fun onStart(owner: LifecycleOwner) {
        if (active) return
        active = true
        loading = true
        try {
            val instance = FirebaseAuth.getInstance()
            auth = instance
            val listener = FirebaseAuth.AuthStateListener { changed ->
                if (active) bindUser(changed.currentUser?.uid)
            }
            authListener = listener
            instance.addAuthStateListener(listener)
        } catch (_: IllegalStateException) {
            loading = false
            message = "פתח את מצב בטלפון כאשר הרכב חונה"
            invalidate()
        }
        main.postDelayed(ticker, 30_000)
    }

    override fun onStop(owner: LifecycleOwner) { stop() }
    override fun onDestroy(owner: LifecycleOwner) { stop(); lifecycle.removeObserver(this) }

    private fun stop() {
        active = false
        main.removeCallbacks(ticker)
        authListener?.let { auth?.removeAuthStateListener(it) }
        authListener = null
        auth = null
        clear()
    }

    private fun clear() {
        generation++
        clearProfiles()
        friendsRegistration?.remove()
        friendsRegistration = null
        friends = emptyList()
        ownerUid = null
        online = false
        page = 0
        loading = false
    }

    private fun clearProfiles() {
        profileGeneration++
        profileRegistrations.forEach { it.remove() }
        profileRegistrations.clear()
        profiles.clear()
    }

    private fun validOwner(uid: String, session: Long): Boolean =
        active && generation == session && ownerUid == uid &&
            auth?.currentUser?.uid == uid

    private fun bindUser(uid: String?) {
        clear()
        if (uid.isNullOrBlank()) {
            message = "התחבר למצב בטלפון כאשר הרכב חונה"
            invalidate()
            return
        }
        ownerUid = uid
        val session = generation
        loading = true
        message = "טוען חברים…"
        invalidate()
        val db = FirebaseFirestore.getInstance()
        friendsRegistration = db.collection("users").document(uid)
            .collection("friends").orderBy("contactName")
            .addSnapshotListener(MetadataChanges.INCLUDE) { snapshot, error ->
                if (!validOwner(uid, session)) return@addSnapshotListener
                if (error != null || snapshot == null || snapshot.metadata.isFromCache) {
                    clearProfiles()
                    online = false
                    friends = emptyList()
                    loading = false
                    message = "אין חיבור מאומת לרשימת החברים"
                    invalidate()
                    return@addSnapshotListener
                }
                val next = snapshot.documents.mapNotNull(::friendFrom)
                loading = false
                online = true
                if (friends != next || profileRegistrations.isEmpty()) {
                    clearProfiles()
                    friends = next
                    page = 0
                    val profileSession = profileGeneration
                    friends.mapNotNull { it.uid }.distinct().forEach { friendUid ->
                        profileRegistrations += db.collection("profiles").document(friendUid)
                            .addSnapshotListener(MetadataChanges.INCLUDE) { profile, failure ->
                                if (validOwner(uid, session) && profileGeneration == profileSession) {
                                    val value = if (failure == null && profile != null &&
                                        !profile.metadata.isFromCache) profile.data else null
                                    if (value == null) profiles.remove(friendUid)
                                    else profiles[friendUid] = value
                                    invalidate()
                                }
                            }
                    }
                }
                message = "עדיין אין חברים. הוסף חברים בטלפון כשהרכב חונה"
                invalidate()
            }
    }

    private fun friendFrom(doc: DocumentSnapshot): Friend? {
        val name = doc.getString("contactName")?.trim()?.take(64)?.takeIf { it.isNotEmpty() } ?: "חבר"
        val uid = doc.getString("friendUid")?.takeIf { it.isNotBlank() && '/' !in it }
        val direct = CarStatusPolicy.dialable(doc.get("phone") as? String)
        val number = direct ?: (doc.get("phones") as? List<*>)
            ?.asSequence()?.mapNotNull { CarStatusPolicy.dialable(it as? String) }?.firstOrNull()
        return Friend(doc.id, uid, name, number)
    }

    private fun millis(profile: Map<String, Any>, field: String): Long? =
        (profile[field] as? Timestamp)?.toDate()?.time

    private fun status(friend: Friend): String {
        val data = friend.uid?.let { profiles[it] }
            ?: return if (friend.uid == null) "לא מותקן מצב" else "זמינות לא ידועה"
        val now = System.currentTimeMillis()
        val activity = CarStatusPolicy.effectiveActivity(
            data["activity"] as? String, millis(data, "activityTimerEndsAt"),
            data["activityTimerPrevious"] as? String, millis(data, "abroadStartsAt"),
            millis(data, "abroadEndsAt"), now
        )
        val availability = CarStatusPolicy.effectiveAvailability(
            data["availability"] as? String, millis(data, "availabilityTimerEndsAt"),
            data["availabilityTimerPrevious"] as? String, now
        )
        return "${CarStatusPolicy.activityLabel(activity)} • ${CarStatusPolicy.availabilityLabel(availability)}"
    }

    private fun toast(text: String) = CarToast.makeText(carContext, text, CarToast.LENGTH_LONG).show()

    private fun call(friend: Friend, uid: String, session: Long) {
        // Reject a stale click from a prior account/list, or an unverified cached list.
        if (!validOwner(uid, session) || !online ||
            friends.none { it.id == friend.id && it.number == friend.number }) return
        val number = friend.number ?: return
        if (carContext.checkSelfPermission(Manifest.permission.CALL_PHONE) != PackageManager.PERMISSION_GRANTED) {
            toast("אשר הרשאת שיחות בטלפון כשהרכב חונה")
            return
        }
        val telecom = carContext.getSystemService(TelecomManager::class.java)
        if (telecom == null) { toast("שיחות אינן זמינות במכשיר זה"); return }
        try {
            // One explicit row press. The Android system phone handles the call.
            telecom.placeCall(Uri.fromParts("tel", number, null), Bundle())
        } catch (_: RuntimeException) {
            toast("לא ניתן להתחיל שיחה")
        }
    }

    override fun onGetTemplate(): Template {
        val title = "מצב – חברים"
        if (loading) return ListTemplate.Builder()
            .setTitle(title).setHeaderAction(Action.APP_ICON).setLoading(true).build()
        if (!online || ownerUid == null || ownerUid != auth?.currentUser?.uid || friends.isEmpty()) return MessageTemplate.Builder(message)
            .setTitle(title).setHeaderAction(Action.APP_ICON).build()

        val limit = carContext.getCarService(ConstraintManager::class.java)
            .getContentLimit(ConstraintManager.CONTENT_LIMIT_TYPE_LIST).coerceAtLeast(1)
        val pageSize = if (friends.size > limit && limit >= 3) limit - 2 else limit
        val lastPage = (friends.size - 1) / pageSize
        page = page.coerceIn(0, lastPage)
        val renderedUid = ownerUid ?: return MessageTemplate.Builder("התחבר בטלפון כשהרכב חונה")
            .setTitle(title).setHeaderAction(Action.APP_ICON).build()
        val renderedGeneration = generation
        val items = ItemList.Builder()
        if (page > 0 && limit >= 3) items.addItem(Row.Builder().setTitle("חברים קודמים")
            .setOnClickListener { page--; invalidate() }.build())
        friends.drop(page * pageSize).take(pageSize).forEach { friend ->
            val row = Row.Builder().setTitle(friend.name).addText(status(friend))
            if (friend.number != null) row.setOnClickListener { call(friend, renderedUid, renderedGeneration) }
            else row.addText("אין מספר לחיוג")
            items.addItem(row.build())
        }
        if (page < lastPage && limit >= 3) items.addItem(Row.Builder().setTitle("חברים נוספים")
            .setOnClickListener { page++; invalidate() }.build())
        return ListTemplate.Builder().setTitle(title).setHeaderAction(Action.APP_ICON)
            .setSingleList(items.build()).build()
    }
}
