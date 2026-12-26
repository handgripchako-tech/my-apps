package dev.armbat

import android.content.ComponentName
import android.os.Bundle
import android.os.IBinder
import android.os.Parcel

/**
 * 復元実験用。本物の Play の課金サービスにつながったら、購入済み一覧を1回聞いてログに残す。
 * ログには応答コードと商品IDだけを出す（購入データ・署名は出さない）。
 */
object BillingProbe {
    private const val TAG = "Armbat"
    private const val DESCRIPTOR = "com.android.vending.billing.IInAppBillingService"
    private const val IS_BILLING_SUPPORTED = IBinder.FIRST_CALL_TRANSACTION
    private const val GET_PURCHASES = IBinder.FIRST_CALL_TRANSACTION + 3

    fun onConnected(name: ComponentName?, service: IBinder?) {
        if (name?.packageName != "com.android.vending" || service == null) return
        if (runCatching { service.interfaceDescriptor }.getOrNull() != DESCRIPTOR) return
        ArmbatLog.i(TAG, "PROBE connected: $name")
        Thread { probe(service) }.start()
    }

    private fun probe(service: IBinder) {
        val pkg = "net.commseed.saigokuotome"
        runCatching {
            call(service, IS_BILLING_SUPPORTED, pkg, null) { reply ->
                ArmbatLog.i(TAG, "PROBE isBillingSupported=${reply.readInt()}")
            }
        }.onFailure { ArmbatLog.i(TAG, "PROBE isBillingSupported failed: $it") }
        runCatching {
            call(service, GET_PURCHASES, pkg, { it.writeString(null) }) { reply ->
                if (reply.readInt() == 0) {
                    ArmbatLog.i(TAG, "PROBE getPurchases: empty reply")
                } else {
                    val result = Bundle.CREATOR.createFromParcel(reply)
                    ArmbatLog.i(
                        TAG,
                        "PROBE getPurchases code=${result.get("RESPONSE_CODE")} " +
                            "items=${result.getStringArrayList("INAPP_PURCHASE_ITEM_LIST")}",
                    )
                }
            }
        }.onFailure { ArmbatLog.i(TAG, "PROBE getPurchases failed: $it") }
    }

    private fun call(
        service: IBinder,
        code: Int,
        pkg: String,
        extra: ((Parcel) -> Unit)?,
        read: (Parcel) -> Unit,
    ) {
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        try {
            data.writeInterfaceToken(DESCRIPTOR)
            data.writeInt(3)
            data.writeString(pkg)
            data.writeString("inapp")
            extra?.invoke(data)
            if (!service.transact(code, data, reply, 0)) error("transact refused")
            reply.readException()
            read(reply)
        } finally {
            data.recycle()
            reply.recycle()
        }
    }
}
