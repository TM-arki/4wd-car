# Raspberry Pi webstyring

Dette setter Raspberry Pi opp som robotens kontrollmaskin:

- Pico kobles til Raspberry Pi med USB.
- Raspberry Pi prøver hjemmenett ved boot og henter siste kode fra GitHub.
- Etter oppdatering starter Raspberry Pi robotens eget Wi-Fi-hotspot.
- Raspberry Pi hoster web-GUI på `http://10.42.0.1:8080`.
- Telefon eller PC kobler seg på robotens Wi-Fi og styrer bilen i nettleseren.

Passord til hjemmenett skal ikke inn i repoet. Det lagres bare lokalt på Raspberry Pi som en NetworkManager-profil.

## 1. Kopier repoet til Raspberry Pi

```bash
cd ~
git clone https://github.com/TM-arki/4wd-car.git
cd 4wd-car
```

Hvis du tester denne PR-branchen før den merges:

```bash
git checkout pi-web-control
```

Etter at branchen er merget til `main`, bruk `main` på Pi.

## 2. Installer webappen

```bash
sudo apt update
sudo apt install -y git curl dnsmasq-base python3-venv python3-pip network-manager
cd ~/4wd-car/host/pi_web_control
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.txt
```

Koble Pico til Raspberry Pi med USB. Sjekk port:

```bash
ls /dev/ttyACM*
```

Vanlig port er `/dev/ttyACM0`.

Test webappen manuelt:

```bash
python app.py --serial-port /dev/ttyACM0 --port 8080
```

Åpne fra en annen maskin på samme nett:

```text
http://raspberrypi.local:8080
```

## 3. Sett opp hjemmenett for auto-oppdatering

Opprett en lagret Wi-Fi-profil som heter `HomeWiFi`. Bytt SSID og passord til ditt hjemmenett når du kjører kommandoen på Pi:

```bash
sudo nmcli connection add type wifi ifname wlan0 con-name HomeWiFi ssid "DITT_WIFI_NAVN"
sudo nmcli connection modify HomeWiFi wifi-sec.key-mgmt wpa-psk
sudo nmcli connection modify HomeWiFi wifi-sec.psk "DITT_WIFI_PASSORD"
sudo nmcli connection modify HomeWiFi connection.autoconnect no
sudo nmcli connection up HomeWiFi
```

Test at Pi har nett:

```bash
ping -c 1 github.com
```

Hvis dette virker, vil Pi prøve `HomeWiFi` ved hver boot, hente siste kode, og så bytte til robot-hotspot.

## 4. Sett opp robotens Wi-Fi-hotspot

```bash
sudo nmcli device wifi hotspot ifname wlan0 con-name Hotspot ssid RobotCar password robot1234
sudo nmcli connection modify Hotspot ipv4.addresses 10.42.0.1/24
sudo nmcli connection modify Hotspot ipv4.method shared
sudo nmcli connection modify Hotspot connection.autoconnect no
sudo nmcli connection modify Hotspot 802-11-wireless.band bg 802-11-wireless.powersave 2 ipv6.method disabled
sudo nmcli connection up Hotspot
```

Koble telefon/PC til Wi-Fi-nettet:

```text
SSID: RobotCar
Passord: robot1234
```

Åpne:

```text
http://10.42.0.1:8080
```

Bytt hotspot-passord før kjøring ute blant folk.

## 5. Start auto-oppdatering og webappen automatisk

```bash
cd ~/4wd-car/host/pi_web_control
sudo cp systemd/robot-boot-update.service /etc/systemd/system/
sudo cp systemd/robot-web-control.service /etc/systemd/system/
sudo cp systemd/robot-hotspot.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable robot-boot-update.service
sudo systemctl enable robot-web-control.service
sudo systemctl enable robot-hotspot.service
sudo systemctl start robot-web-control.service
```

`robot-web-control.service` venter på oppdatering og hotspot. Ved boot skjer dette:

1. Et privilegert forsteg prøver `HomeWiFi` (maks. 12 sekunder for tilkoblingen), med mindre Pi allerede har internett.
2. Hvis den får nett, kjører den `git fetch` og `git reset --hard` til valgt branch.
3. Den oppdaterer Python-avhengigheter fra `requirements.txt`.
4. Den synkroniserer service-filene til `/etc/systemd/system` med `scripts/install_services.sh` (se under).
5. Hvis kamerapakkene mangler, prøver den `requirements-camera.txt` i maks. 30 sekunder. Feiler det, starter webappen uten kamera.
6. `robot-hotspot.service` starter `Hotspot` med nettverksrettigheter, også hvis oppdateringsjobben feiler eller går over tidsgrensen på 90 sekunder. To tilkoblingsforsøk får maks. 15 sekunder hver; feil vises i journalen.
7. Webserveren starter.

Git og Python-oppdatering kjøres fortsatt som `pi`. Hotspot-tjenesten beholder
profilens SSID og passord, bruker 2,4 GHz, slår av Wi-Fi-strømsparing og setter
opp DHCP på `10.42.0.1/24`. En manglende `Hotspot`-profil må opprettes i steg 4.
Nettverksoppsettet følger [NetworkManagers profilinnstillinger](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/nm-settings-nmcli.html).
Tjenestene bruker `Wants=` og `After=` slik at en mislykket oppdatering ikke
blokkerer hotspot eller webapp; se [systemd-avhengigheter](https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html).

### Automatisk synkronisering av service-filene

Ved hver oppstart kopierer oppdateringen service-filene fra repoet til
`/etc/systemd/system` når de er endret, kjører `daemon-reload` og aktiverer
alle tre tjenestene. Det krever at `pi` har passordløs `sudo`, som er standard
på Raspberry Pi OS (*antakelse for denne Pien; sjekk med `sudo -n true`*).
En ny `robot-web-control.service` gjelder allerede samme oppstart; en ny
`robot-boot-update.service` gjelder fra neste oppstart. Resultatet vises som
**Systemd units** i webgrensesnittet (`updated`, `unchanged`,
`manual-install-required` eller `failed: ...`) og lagres i
`.robot_state/services-status.json`.

Uten passordløs `sudo` må filene installeres manuelt én gang:

```bash
sudo bash ~/4wd-car/host/pi_web_control/scripts/install_services.sh
sudo reboot
```

Hotspot-start bryter en eventuell SSH-forbindelse over hjemmenett på samme
Wi-Fi-adapter.

Før de nye tjenestefilene er installert, beholder oppdateringsskriptet den
gamle hotspot-starten og forsøket på hjemmenett. En ren Git-oppdatering fjerner
dermed ikke hotspot-starten, men rettighetsrettingen krever de nye tjenestene.

Standard branch i service-filen er `main`. Hvis du tester PR-branchen før merge, endre dette i `/etc/systemd/system/robot-boot-update.service`:

```text
Environment=ROBOT_GIT_BRANCH=pi-web-control
```

Hvis brukeren på Pi ikke heter `pi`, endre `User=pi` og `/home/pi/...` i begge service-filene.

## 6. Manuell test av boot-update

```bash
sudo systemctl start robot-boot-update.service
journalctl -u robot-boot-update.service -n 100 --no-pager
```

Sjekk webappen:

```bash
sudo systemctl status robot-web-control.service
journalctl -u robot-web-control.service -n 80 --no-pager
```

## 7. Oppstartssjekk

1. Løft bilen slik at hjulene kan spinne fritt første gang.
2. Slå på motorstrøm, men hold fysisk nødstopp tilgjengelig.
3. Start Raspberry Pi.
4. Vent opptil ca. 135 sekunder hvis både oppdatering og hotspot bruker hele tidsgrensen.
5. Koble telefon/PC til `RobotCar`.
6. Åpne `http://10.42.0.1:8080`.
7. Trykk `STOP` først.
8. Test ett hjul av gangen med lav hastighetsgrense.

## RealSense D435: RGB livestream

Webgrensesnittet har et kamerafelt med **Start camera / Pause camera**.
Det viser RGB som MJPEG i 640 × 480 ved 15 fps, uten lyd eller dybdedata.
Alle nettlesere deler én kameratilkobling. Kameraet frigjøres etter at siste
visning er lukket, og settes på pause når nettleserfanen skjules.
Ved USB-feil prøver serveren igjen automatisk; feilen vises i kamerafeltet.
Kameraet er valgfritt: manglende kamera/SDK hindrer ikke webappen i å starte.

Installer i samme Python-miljø som webtjenesten bruker:

```bash
cd ~/4wd-car/host/pi_web_control
.venv/bin/python -m pip install -r requirements-camera.txt
sudo systemctl restart robot-web-control.service
```

Åpne webgrensesnittet og trykk **Start camera**. Streamen finnes også direkte på
`/camera/stream.mjpg`, og status på `/api/camera/status`.
Koble D435 til en USB 3-port med en kabel som støtter USB 3, og bruk stabil strøm.
På Linux bruker appen RGB-inngangen via V4L2 og trenger ikke RealSense SDK.
Den finner D435-ens RGB-interface automatisk, også dersom `/dev/video`-nummeret endres.
Brukeren som kjører tjenesten må ha tilgang til videoutstyret (vanligvis gruppen `video`).
`ROBOT_CAMERA_DEVICE` kan overstyre enhetsstien ved behov.
På andre plattformer brukes SDK-backend med separat installasjon av `pyrealsense2`;
se [RealSense SDK](https://github.com/realsenseai/librealsense).
Lukk andre programmer som bruker kameraet før testen.

Dette er en enkel forhåndsvisning. Forsinkelse og belastning må måles på den
faktiske Pien før strømmen brukes som grunnlag for kjøring.

## Joystick og svinger

Joysticken bruker en kontinuerlig dødsone rundt null. Under vanlig kjøring
bremses innerhjulene i svingen uten at de automatisk reverserer. Nær nøytral
gass blandes styringen gradvis over til rotasjon på stedet. Høyre utslag betyr
rotasjon mot høyre også ved rygging. Tank-testen gir fortsatt direkte kontroll
over venstre og høyre side. Motorrekkefølge og retninger følger den bekreftede
koblingen.

Når fanen skjules eller vinduet mister fokus, nullstilles kjørehjerteslaget
og STOP sendes. Pien stopper ved utløpt kommandoleie på 300 ms; Pico har i
tillegg sin egen watchdog på 400 ms. STOP er serialisert med kjørekommandoene.

## Feilsøking

```bash
ls /dev/ttyACM*
nmcli connection show
nmcli device status
sudo systemctl status robot-boot-update.service
sudo systemctl status robot-hotspot.service
sudo systemctl status robot-web-control.service
journalctl -u robot-boot-update.service -n 100 --no-pager
journalctl -u robot-hotspot.service -n 100 --no-pager
journalctl -u robot-web-control.service -n 80 --no-pager
```

Hvis Pico får en annen port enn `/dev/ttyACM0`, test manuelt med riktig port først. Etterpå kan service-filen oppdateres.

Hvis Pi ikke får internett, beholdes lokal kode og hotspot starter likevel.
En enkelt Wi-Fi-adapter veksler mellom hjemmenett og hotspot; den holder ikke
begge forbindelsene aktive samtidig.
