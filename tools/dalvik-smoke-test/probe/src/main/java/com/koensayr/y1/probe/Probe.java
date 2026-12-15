package com.koensayr.y1.probe;

import android.app.Service;
import android.content.ComponentName;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.IBinder;
import android.os.Parcel;
import android.util.Log;

/**
 * Binds to Y1Bridge the way MtkBt does and logs the raw reply of every
 * transaction code, so two Y1Bridge builds can be diffed on Dalvik.
 * Driven by tools/dalvik-smoke-test.sh.
 */
public class Probe extends Service implements ServiceConnection {

    private static final String TAG = "Y1Probe";

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        Intent bind = new Intent("com.android.music.MediaPlaybackService");
        if (!bindService(bind, this, BIND_AUTO_CREATE)) {
            Log.i(TAG, "bind failed");
            Log.i(TAG, "done");
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    @Override
    public void onServiceConnected(ComponentName name, IBinder binder) {
        Log.i(TAG, "connected " + name.flattenToShortString());
        int[] codes = new int[39];
        for (int c = 1; c <= 37; c++) codes[c - 1] = c;
        codes[37] = 99;
        codes[38] = IBinder.INTERFACE_TRANSACTION;
        for (int code : codes) {
            Parcel data = Parcel.obtain();
            Parcel reply = Parcel.obtain();
            try {
                if (code != IBinder.INTERFACE_TRANSACTION) {
                    data.writeInterfaceToken("com.mediatek.bluetooth.avrcp.IBTAvrcpMusic");
                }
                switch (code) {
                    case 1: case 2: data.writeStrongBinder(null); break;
                    case 3: data.writeByte((byte) 1); data.writeInt(0); break;
                    case 4: data.writeByte((byte) 2); data.writeByte((byte) 3); break;
                    case 99: data.writeByte((byte) 3); data.writeByte((byte) 2); break;
                    default: break;
                }
                boolean handled = binder.transact(code, data, reply, 0);
                StringBuilder hex = new StringBuilder();
                for (byte b : reply.marshall()) hex.append(String.format("%02x", b & 0xff));
                Log.i(TAG, "code=" + code + " handled=" + handled + " reply=" + hex);
            } catch (Throwable t) {
                Log.i(TAG, "code=" + code + " threw " + t);
            } finally {
                data.recycle();
                reply.recycle();
            }
        }
        Log.i(TAG, "done");
        unbindService(this);
        stopSelf();
    }

    @Override
    public void onServiceDisconnected(ComponentName name) {
        Log.i(TAG, "disconnected");
    }
}
