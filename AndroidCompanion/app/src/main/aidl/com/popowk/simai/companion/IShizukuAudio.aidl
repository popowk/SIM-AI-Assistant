package com.popowk.simai.companion;
import android.os.ParcelFileDescriptor;
interface IShizukuAudio {
    int probe() = 1;
    boolean startAudio(in ParcelFileDescriptor socket) = 2;
    boolean startAudioV2(in ParcelFileDescriptor socket) = 3;
    boolean startAudioV3(in ParcelFileDescriptor socket) = 4;
    void destroy() = 16777114;
}
