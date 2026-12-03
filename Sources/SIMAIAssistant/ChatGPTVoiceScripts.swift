#if os(macOS)

// Kept separate from WebKit lifecycle and user interface; original JavaScript is unchanged.
enum ChatGPTVoiceScripts {
        static let isolatedMedia = #"""
        (() => {
          if (location.protocol !== 'https:' ||
              !(location.hostname === 'chatgpt.com' ||
                location.hostname.endsWith('.chatgpt.com'))) return;
          if (window.__simaiAudioIsolationInstalled) return;
          window.__simaiAudioIsolationInstalled = true;
          window.__simaiAudioSinkID = '';
          window.__simaiAudioElements = new Set();
          // The previous version only checked WKWebView capture ACTIVE.
          // This proves *a* mic was running, not that the caller's BlackHole
          // 2ch was selected. Constrain the actual official page getUserMedia
          // request, and refuse to hand a wrong input stream to the website.
          window.__simaiMicRouteCode = 'WAITING_FOR_CAPTURE';
          window.__simaiAudioContexts = window.__simaiAudioContexts || new Set();
          // Signals from iframes are sent to the host via the normal WebKit
          // message handler. We never read/ship audio, transcript, cookies,
          // media URLs or the site's DOM.
          const reportMic = code => {
            try {
              window.webkit.messageHandlers.simaiMicRoute.postMessage(code);
            } catch (_) {}
          };
          const discoverDevices = async () => {
            if (!navigator.mediaDevices || typeof navigator.mediaDevices.enumerateDevices !== 'function') return;
            try {
              const devs = await navigator.mediaDevices.enumerateDevices();
              const bh2 = devs.find(d => d.kind === 'audioinput'
                && (d.label || '').toLowerCase().includes('blackhole 2ch'));
              if (bh2 && bh2.deviceId) window.__simaiBlackHole2DeviceId = bh2.deviceId;
              const bh16 = devs.find(d => d.kind === 'audiooutput'
                && (d.label || '').toLowerCase().includes('blackhole 16ch'));
              if (bh16 && bh16.deviceId) {
                window.__simaiAudioSinkID = bh16.deviceId;
                for (const el of (window.__simaiAudioElements || [])) {
                  if (typeof el.setSinkId === 'function' && el.sinkId !== bh16.deviceId) {
                    try { Promise.resolve(el.setSinkId(bh16.deviceId)).catch(() => {}); } catch (_) {}
                  }
                }
                for (const ctx of (window.__simaiAudioContexts || [])) {
                  if (typeof ctx.setSinkId === 'function' && ctx.sinkId !== bh16.deviceId) {
                    try { Promise.resolve(ctx.setSinkId(bh16.deviceId)).catch(() => {}); } catch (_) {}
                  }
                }
              }
            } catch (_) {}
          };
          discoverDevices();
          if (navigator.mediaDevices && typeof navigator.mediaDevices.addEventListener === 'function') {
            navigator.mediaDevices.addEventListener('devicechange', discoverDevices);
          }
          let micHeartbeat = 0;
          const observeVerifiedTracks = () => {
            if (micHeartbeat) return;
            micHeartbeat = setInterval(() => {
              const live = [...window.__simaiMicTracks]
                .some(t => t.readyState === 'live');
              if (live) reportMic('BLACKHOLE2_CAPTURE_VERIFIED');
              else {
                clearInterval(micHeartbeat);
                micHeartbeat = 0;
                reportMic('BLACKHOLE2_TRACK_ENDED');
              }
            }, 2500);
          };
          // Observe only an anonymous RMS threshold on the actual, verified
          // local BlackHole2 track. No speech, samples, device IDs, or URLs
          // cross into Swift, and the analyser is not connected to speakers.
          const monitorMicEnergy = track => {
            try {
              const Ctx = window.AudioContext || window.webkitAudioContext;
              if (!Ctx) { reportMic('BLACKHOLE2_SIGNAL_METER_UNAVAILABLE'); return; }
              const ctx = new Ctx();
              const source = ctx.createMediaStreamSource(new MediaStream([track]));
              const analyser = ctx.createAnalyser();
              analyser.fftSize = 1024;
              source.connect(analyser);
              // WebKit may not process an analyser-only graph consistently.
              // Connect it to an explicitly ZERO-gain destination so the
              // analyser is pulled without replaying the caller to speakers
              // or leaking audio into the GPT return device.
              const silentOutput = ctx.createGain();
              silentOutput.gain.value = 0;
              analyser.connect(silentOutput);
              silentOutput.connect(ctx.destination);
              Promise.resolve(ctx.resume()).catch(() => {});
              const samples = new Float32Array(analyser.fftSize);
              let quiet = 0, previous = '';
              const check = setInterval(() => {
                if (track.readyState !== 'live') {
                  clearInterval(check);
                  source.disconnect();
                  try { analyser.disconnect(); silentOutput.disconnect(); } catch (_) {}
                  Promise.resolve(ctx.close()).catch(() => {});
                  return;
                }
                if (track.muted) {
                  if (previous !== 'muted') {
                    previous = 'muted';
                    reportMic('BLACKHOLE2_TRACK_MUTED');
                  }
                  return;
                }
                if (ctx.state !== 'running') {
                  Promise.resolve(ctx.resume()).catch(() => {});
                  if (previous !== 'unavailable') {
                    previous = 'unavailable';
                    reportMic('BLACKHOLE2_SIGNAL_METER_UNAVAILABLE');
                  }
                  return;
                }
                analyser.getFloatTimeDomainData(samples);
                let power = 0;
                for (let i = 0; i < samples.length; i++)
                  power += samples[i] * samples[i];
                const rms = Math.sqrt(power / samples.length);
                if (rms >= 0.0015) {
                  quiet = 0;
                  if (previous !== 'present') {
                    previous = 'present';
                    reportMic('BLACKHOLE2_SIGNAL_PRESENT');
                  }
                } else if (++quiet >= 6 && previous !== 'silent') {
                  previous = 'silent';
                  reportMic('BLACKHOLE2_SIGNAL_SILENT');
                }
              }, 1000);
            } catch (_) {
              reportMic('BLACKHOLE2_SIGNAL_METER_UNAVAILABLE');
            }
          };

          const isBlackHoleTrack = track => {
            if (!track || track.kind !== 'audio' || track.readyState !== 'live') return false;
            const label = (track.label || '').toLowerCase();
            const settings = track.getSettings ? track.getSettings() : {};
            if (label.includes('blackhole 2ch')) return true;
            if (window.__simaiBlackHole2DeviceId && settings.deviceId === window.__simaiBlackHole2DeviceId) return true;
            return false;
          };

          const attachVerifiedTrack = track => {
            if (!track || track.kind !== 'audio' ||
                track.readyState !== 'live') return;
            if (!isBlackHoleTrack(track)) {
              window.__simaiMicRouteCode = 'WRONG_CAPTURE_DEVICE';
              reportMic('WRONG_CAPTURE_DEVICE');
              return;
            }
            if (window.__simaiMicTracks.has(track)) return;
            window.__simaiMicTracks.add(track);
            monitorMicEnergy(track);
            track.addEventListener('mute', () => reportMic('BLACKHOLE2_TRACK_MUTED'));
            track.addEventListener('unmute', () => reportMic('BLACKHOLE2_TRACK_UNMUTED'));
            track.addEventListener('ended', () => {
              window.__simaiMicTracks.delete(track);
              if (![...window.__simaiMicTracks].some(t => t.readyState === 'live')) {
                reportMic('BLACKHOLE2_TRACK_ENDED');
              }
            });
            window.__simaiMicRouteCode = 'BLACKHOLE2_CAPTURE_VERIFIED';
            reportMic('BLACKHOLE2_CAPTURE_VERIFIED');
            observeVerifiedTracks();
          };

          window.__simaiMicTracks = new Set();
          if (navigator.mediaDevices &&
              typeof navigator.mediaDevices.getUserMedia === 'function') {
            const originalCapture =
              navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
            const originalDevices =
              navigator.mediaDevices.enumerateDevices.bind(navigator.mediaDevices);
            navigator.mediaDevices.getUserMedia = async function(request) {
              if (!request || !request.audio) return originalCapture(request);
              window.__simaiMicRouteCode = 'BLACKHOLE2_CHECKING';
              if (!window.__simaiBlackHole2DeviceId) {
                await discoverDevices();
              }
              const audioConstraints = request.audio === true
                ? {} : {...request.audio};
              delete audioConstraints.deviceId;
              // Telephony PCM is already processed. Browser echo cancellation
              // and noise suppression can suppress virtual microphone speech.
              audioConstraints.echoCancellation = false;
              audioConstraints.noiseSuppression = false;
              audioConstraints.autoGainControl = false;
              if (window.__simaiBlackHole2DeviceId) {
                audioConstraints.deviceId =
                  {exact: window.__simaiBlackHole2DeviceId};
              }
              let stream;
              try {
                stream = await originalCapture(
                  {...request, audio: audioConstraints});
              } catch (err) {
                if (audioConstraints.deviceId) {
                  delete audioConstraints.deviceId;
                  delete window.__simaiBlackHole2DeviceId;
                  try {
                    stream = await originalCapture({...request, audio: audioConstraints});
                  } catch (retryErr) {
                    window.__simaiMicRouteCode = 'BLACKHOLE2_CAPTURE_FAILED';
                    reportMic('BLACKHOLE2_CAPTURE_FAILED');
                    throw retryErr;
                  }
                } else {
                  window.__simaiMicRouteCode = 'BLACKHOLE2_CAPTURE_FAILED';
                  reportMic('BLACKHOLE2_CAPTURE_FAILED');
                  throw err;
                }
              }
              let updated = [];
              try { updated = await originalDevices(); } catch (_) {}
              const target = updated.find(d => d.kind === 'audioinput'
                && (d.label || '').toLowerCase().includes('blackhole 2ch'));
              if (target && target.deviceId) {
                window.__simaiBlackHole2DeviceId = target.deviceId;
              }
              const tracks = stream.getAudioTracks();
              let matching = !!target && tracks.length > 0 &&
                tracks.every(t => t.readyState === 'live' &&
                  ((t.getSettings && t.getSettings().deviceId === target.deviceId)
                    || (t.label || '').toLowerCase().includes('blackhole 2ch')));
              if (!matching && target && target.deviceId) {
                try {
                  const targetConstraints = {
                    ...request,
                    audio: request.audio === true ? {} : {...request.audio}
                  };
                  targetConstraints.audio.deviceId = {exact: target.deviceId};
                  targetConstraints.audio.echoCancellation = false;
                  targetConstraints.audio.noiseSuppression = false;
                  targetConstraints.audio.autoGainControl = false;
                  const targetStream = await originalCapture(targetConstraints);
                  const targetTracks = targetStream.getAudioTracks();
                  if (targetTracks.length > 0 && targetTracks.every(t => t.readyState === 'live')) {
                    tracks.forEach(t => { try { t.stop(); } catch (_) {} });
                    stream = targetStream;
                    matching = true;
                  }
                } catch (_) {}
              }
              if (matching) {
                const verifiedTracks = stream.getAudioTracks();
                verifiedTracks.forEach(attachVerifiedTrack);
                window.__simaiMicRouteCode = 'BLACKHOLE2_CAPTURE_VERIFIED';
                reportMic('BLACKHOLE2_CAPTURE_VERIFIED');
              } else {
                window.__simaiMicRouteCode =
                  target ? 'WRONG_CAPTURE_DEVICE' : 'BLACKHOLE2_NOT_VISIBLE';
                reportMic(window.__simaiMicRouteCode);
              }
              return stream;
            };
          } else {
            window.__simaiMicRouteCode = 'VOICE_CAPTURE_UNSUPPORTED';
          }

          // Some WebRTC libraries obtain microphone tracks in another
          // execution path and attach them directly to RTCPeerConnection.
          // Observe that final local audio track too, without changing the
          // library's original synchronous addTrack behavior.
          const verifyOutgoingTrack = async track => {
            if (!track || track.kind !== 'audio' ||
                track.readyState !== 'live') return;
            let available = [];
            try { available = await navigator.mediaDevices.enumerateDevices(); }
            catch (_) {}
            const target = available.find(d => d.kind === 'audioinput' &&
              (d.label || '').toLowerCase().includes('blackhole 2ch'));
            const settings = track.getSettings ? track.getSettings() : {};
            if (target && ((settings.deviceId &&
                            settings.deviceId === target.deviceId) ||
                           (track.label || '').toLowerCase().includes('blackhole 2ch'))) {
              attachVerifiedTrack(track);
            } else {
              window.__simaiMicRouteCode =
                target ? 'WRONG_CAPTURE_DEVICE' : 'BLACKHOLE2_NOT_VISIBLE';
              reportMic(window.__simaiMicRouteCode);
            }
          };
          // Verify whether microphone samples reach the actual WebRTC sender.
          // Only fixed presence/silence codes cross to Swift; no packets,
          // media bytes, identifiers, transcript or remote session data.
          const observeSenderEnergy = sender => {
            if (!sender || typeof sender.getStats !== 'function' ||
                sender.__simaiEnergyObserved) return;
            sender.__simaiEnergyObserved = true;
            let previousEnergy = null, previousPackets = null, last = '';
            const check = setInterval(async () => {
              if (!sender.track || sender.track.readyState !== 'live') {
                clearInterval(check);
                return;
              }
              try {
                const stats = await sender.getStats();
                let energy = null, packets = null;
                stats.forEach(report => {
                  if (report.type === 'outbound-rtp' &&
                      (report.kind === 'audio' || report.mediaType === 'audio') &&
                      typeof report.totalAudioEnergy === 'number') {
                    energy = report.totalAudioEnergy;
                    packets = typeof report.packetsSent === 'number'
                      ? report.packetsSent : null;
                  }
                });
                if (energy !== null && previousEnergy !== null &&
                    (packets === null || previousPackets === null ||
                     packets > previousPackets)) {
                  const code = energy > previousEnergy + 0.00001
                    ? 'BLACKHOLE2_RTP_AUDIO_PRESENT'
                    : 'BLACKHOLE2_RTP_AUDIO_SILENT';
                  if (code !== last) { last = code; reportMic(code); }
                }
                previousEnergy = energy;
                previousPackets = packets;
              } catch (_) {}
            }, 3000);
          };
          if (typeof RTCPeerConnection === 'function' &&
              typeof RTCPeerConnection.prototype.addTrack === 'function') {
            const originalAddTrack = RTCPeerConnection.prototype.addTrack;
            RTCPeerConnection.prototype.addTrack = function(track, ...streams) {
              const sender = originalAddTrack.call(this, track, ...streams);
              if (track && track.kind === 'audio') {
                Promise.resolve().then(() => verifyOutgoingTrack(track))
                  .catch(() => {});
                observeSenderEnergy(sender);
              }
              return sender;
            };
          }
          if (typeof RTCRtpSender === 'function' &&
              typeof RTCRtpSender.prototype.replaceTrack === 'function') {
            const originalReplaceTrack = RTCRtpSender.prototype.replaceTrack;
            RTCRtpSender.prototype.replaceTrack = function(track) {
              const result = originalReplaceTrack.call(this, track);
              if (track && track.kind === 'audio') {
                Promise.resolve(result).then(() => verifyOutgoingTrack(track))
                  .catch(() => {});
              }
              return result;
            };
          }

          // Also intercept AudioContext / webkitAudioContext playback so Web Audio
          // API output is routed to BlackHole 16ch instead of physical speakers.
          const routeAudioContext = ctx => {
            const sink = window.__simaiAudioSinkID;
            if (sink && typeof ctx.setSinkId === 'function' && ctx.sinkId !== sink) {
              try { Promise.resolve(ctx.setSinkId(sink)).catch(() => {}); } catch (_) {}
            }
          };
          const NativeAudioContext = window.AudioContext;
          if (typeof NativeAudioContext === 'function') {
            const WrappedAudioContext = function(...args) {
              const ctx = new NativeAudioContext(...args);
              if (window.__simaiAudioContexts.size < 50) {
                window.__simaiAudioContexts.add(ctx);
              }
              routeAudioContext(ctx);
              return ctx;
            };
            WrappedAudioContext.prototype = NativeAudioContext.prototype;
            window.AudioContext = WrappedAudioContext;
          }
          const NativeWebKitAudioContext = window.webkitAudioContext;
          if (typeof NativeWebKitAudioContext === 'function' && NativeWebKitAudioContext !== NativeAudioContext) {
            const WrappedWebKitAudioContext = function(...args) {
              const ctx = new NativeWebKitAudioContext(...args);
              if (window.__simaiAudioContexts.size < 50) {
                window.__simaiAudioContexts.add(ctx);
              }
              routeAudioContext(ctx);
              return ctx;
            };
            WrappedWebKitAudioContext.prototype = NativeWebKitAudioContext.prototype;
            window.webkitAudioContext = WrappedWebKitAudioContext;
          }

          // Preserve the site's real click user activation. The prior
          // setSinkId(...).then(() => play()) deferred play past the trusted
          // gesture and could cause NotAllowedError ("tap to play").
          // Never delay the site's own play() behind a Promise.
          window.__simaiAutoplayBlocked = false;
          const nativePlay = HTMLMediaElement.prototype.play;
          HTMLMediaElement.prototype.play = function(...args) {
            if (window.__simaiAudioElements.size < 200) {
              window.__simaiAudioElements.add(this);
            }
            const sink = window.__simaiAudioSinkID;
            if (sink && typeof this.setSinkId === 'function'
                && this.sinkId !== sink) {
              try { Promise.resolve(this.setSinkId(sink)).catch(() => {}); }
              catch (_) {}
            }
            const playback = nativePlay.apply(this, args);
            if (playback && typeof playback.catch === 'function') {
              playback.catch(error => {
                if (error && error.name === 'NotAllowedError') {
                  window.__simaiAutoplayBlocked = true;
                }
              });
            }
            return playback;
          };
          for (const event of ['pointerdown','keydown','touchstart']) {
            document.addEventListener(event, e => {
              if (e.isTrusted) window.__simaiAutoplayBlocked = false;
            }, true);
          }
        })();
        """#
}
#endif
