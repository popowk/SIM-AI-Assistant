package com.popowk.simai.companion;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.nsd.NsdManager;
import android.os.SystemClock;
import android.net.nsd.NsdServiceInfo;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.util.Log;

/**
 * mDNS (Bonjour) service advertiser for zero-configuration Mac discovery over Wi-Fi.
 */
public final class NsdHelper {
    private static final String TAG = "SIMAINsd";
    private static final String SERVICE_TYPE = "_simai._tcp";
    private NsdManager nsdManager;
    private NsdManager.RegistrationListener registrationListener;
    private WifiManager.MulticastLock multicastLock;
    private String advertisedIP = "";
    private String advertisedPin = "";
    private String advertisedNetwork = "";
    private long registrationStartedAt;
    private long retryAfter;
    private boolean registered;

    public synchronized void register(Context context, int port, String pin) {
        LanAddress lan = currentLan(context);
        if (lan == null || pin == null || !pin.matches("[a-f0-9]{64}")) {
            unregister(); retryAfter = 0; return;
        }
        long now = SystemClock.elapsedRealtime();
        boolean same = lan.ip.equals(advertisedIP) && lan.network.equals(advertisedNetwork)
                && pin.equals(advertisedPin);
        if (registrationListener != null && same
                && NsdRegistrationPolicy.keep(registered, registrationStartedAt, now)) return;
        if (registrationListener == null && now < retryAfter) return;
        unregister();
        String wifiIp = lan.ip;
        advertisedIP = wifiIp;
        advertisedNetwork = lan.network;
        advertisedPin = pin;
        registrationStartedAt = now;
        registered = false;
        try {
            WifiManager wm = (WifiManager) context.getApplicationContext().getSystemService(Context.WIFI_SERVICE);
            if (wm != null) {
                try {
                    multicastLock = wm.createMulticastLock("SIMAIMulticastLock");
                    multicastLock.setReferenceCounted(true);
                    multicastLock.acquire();
                } catch (Throwable t) {
                    Log.w(TAG, "Failed to acquire MulticastLock: " + t.getMessage());
                }
            }

            nsdManager = (NsdManager) context.getSystemService(Context.NSD_SERVICE);
            if (nsdManager == null) { unregister(); return; }

            NsdServiceInfo serviceInfo = new NsdServiceInfo();
            String rawModel = Build.MODEL != null ? Build.MODEL : "Android";
            String deviceName = "SIMAI-" + rawModel.replaceAll("[^a-zA-Z0-9-]", "");
            if (deviceName.length() > 30) deviceName = deviceName.substring(0, 30);
            serviceInfo.setServiceName(deviceName);
            serviceInfo.setServiceType(SERVICE_TYPE);
            serviceInfo.setPort(port);
            serviceInfo.setAttribute("ipv4", wifiIp);
            serviceInfo.setAttribute("port", String.valueOf(port));
            // A public certificate fingerprint is a discovery hint only, never a credential.
            serviceInfo.setAttribute("pin", pin);

            registrationListener = new NsdManager.RegistrationListener() {
                @Override
                public void onServiceRegistered(NsdServiceInfo nsdServiceInfo) {
                    synchronized (NsdHelper.this) {
                        if (registrationListener == this) registered = true;
                    }
                }

                @Override
                public void onRegistrationFailed(NsdServiceInfo serviceInfo, int errorCode) {
                    synchronized (NsdHelper.this) {
                        if (registrationListener == this) {
                            unregister();
                            retryAfter = SystemClock.elapsedRealtime() + 3000;
                        }
                    }
                    Log.w(TAG, "mDNS Registration failed: " + errorCode);
                }

                @Override
                public void onServiceUnregistered(NsdServiceInfo arg0) {
                    synchronized (NsdHelper.this) {
                        if (registrationListener == this) {
                            unregister();
                            retryAfter = SystemClock.elapsedRealtime() + 3000;
                        }
                    }
                }

                @Override
                public void onUnregistrationFailed(NsdServiceInfo serviceInfo, int errorCode) {
                    Log.w(TAG, "mDNS Unregistration failed: " + errorCode);
                }
            };

            nsdManager.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, registrationListener);
        } catch (Throwable t) {
            unregister();
            retryAfter = SystemClock.elapsedRealtime() + 3000;
            Log.w(TAG, "Failed to start NSD");
        }
    }

    public synchronized void unregister() {
        NsdManager.RegistrationListener old = registrationListener;
        registrationListener = null;
        advertisedIP = ""; advertisedPin = ""; advertisedNetwork = "";
        registered = false; registrationStartedAt = 0;
        if (nsdManager != null && old != null) {
            try {
                nsdManager.unregisterService(old);
            } catch (Throwable t) {
                Log.w(TAG, "Failed to unregister NSD: " + t.getMessage());
            }
        }
        if (multicastLock != null) {
            try { if (multicastLock.isHeld()) multicastLock.release(); }
            catch (Throwable ignored) {}
            multicastLock = null;
        }
    }

    private static final class LanAddress {
        final String ip, network;
        LanAddress(String ip, String network) { this.ip = ip; this.network = network; }
    }

    /** Use current link properties, not WifiInfo's potentially stale DHCP IP.
     * Local-only Wi-Fi remains discoverable even when cellular is the default.
     * Never publish a cellular or VPN address. Network identity also detects
     * a rejoin where DHCP happens to return the same IPv4 address. */
    private static LanAddress currentLan(Context context) {
        try {
            ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
            if (cm == null) return null;
            Network active = cm.getActiveNetwork();
            LanAddress wifi = null, ethernet = null;
            for (Network network : cm.getAllNetworks()) {
                NetworkCapabilities caps = cm.getNetworkCapabilities(network);
                LinkProperties links = cm.getLinkProperties(network);
                if (caps == null || links == null || caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue;
                boolean isWifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI);
                if (!isWifi && !caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) continue;
                for (android.net.LinkAddress link : links.getLinkAddresses()) {
                    java.net.InetAddress address = link.getAddress();
                    if (!(address instanceof java.net.Inet4Address) || address.isAnyLocalAddress()
                            || address.isLoopbackAddress() || address.isLinkLocalAddress()
                            || address.isMulticastAddress()) continue;
                    String ip = address.getHostAddress();
                    if (ip == null) continue;
                    LanAddress found = new LanAddress(ip, Long.toString(network.getNetworkHandle()));
                    if (network.equals(active)) return found;
                    if (isWifi && (wifi == null || ip.compareTo(wifi.ip) < 0)) wifi = found;
                    if (!isWifi && (ethernet == null || ip.compareTo(ethernet.ip) < 0)) ethernet = found;
                }
            }
            return wifi != null ? wifi : ethernet;
        } catch (RuntimeException unavailable) {
            return null;
        }
    }

    public static String getWifiIpAddress(Context context) {
        LanAddress lan = currentLan(context);
        return lan == null ? null : lan.ip;
    }
}
