# Unturned: vrienden laten meedoen via internet

<!-- Woorden tussen accolades, zoals {poort}, vult de webinterface in met de gegevens van jouw
server (open deze uitleg vanaf de pagina van de server, sectie Verbinden). -->

Vrienden op **jouw wifi** kunnen meteen meedoen met het adres `{ip}` en poort `{poort}`.
Voor vrienden die **ergens anders** zitten, kies je één van de twee manieren hieronder.

**Weet je het niet? Neem manier 1.** Je hoeft niets aan je router te veranderen.

| | Moeilijkheid | Wat je vrienden invullen |
|---|---|---|
| **1. Server Code** | Makkelijk, je hebt een Steam-account nodig | Een code |
| **2. Port forwarding** | Gemiddeld, je moet in je router | Je internetadres en de poort |

## Manier 1: Server Code (aanbevolen)

Met een gratis **Steam login token** (afgekort *GSLT*) meldt je server zich aan bij Steam. Hij krijgt
dan een vaste **Server Code**, waarmee vrienden overal ter wereld kunnen verbinden.

### Stap 1: maak een token

1. Ga naar [steamcommunity.com/dev/managegameservers](https://steamcommunity.com/dev/managegameservers)
   en meld je aan met je Steam-account.
2. Vul bij **App ID** dit getal in: `304930`.
3. Vul bij **Memo** de naam van je server in: `{server}`.
4. Klik op **Create**. In de tabel verschijnt een **Login Token**: een code van 32 letters en
   cijfers. Kopieer die.

Krijg je een foutmelding? Steam maakt alleen tokens voor accounts die geen *limited* account zijn
(er is al eens minstens 5 dollar uitgegeven), een gsm-nummer gekoppeld hebben en Unturned in de
bibliotheek hebben. De precieze voorwaarden staan op dezelfde pagina.

### Stap 2: zet de token in je server

1. Open de pagina van je server en ga naar **Verbinden** ([naar die sectie]({serverpagina}#join)).
2. Plak de token in het veld onder **Steam login token (GSLT) instellen**.
3. Klik op **Instellen en herstarten**. De server start opnieuw; dat duurt een paar minuten.

### Stap 3: geef de Server Code aan je vrienden

Als de server klaar is, staat onder **Verbinden** een **Server Code**. Klik op **Kopiëren** en stuur
die code naar je vrienden. De code blijft dezelfde, ook na een herstart.

Houd de token geheim: met jouw token kan iemand anders een server op jouw naam draaien.

## Manier 2: port forwarding

Je laat je router het verkeer voor Unturned doorsturen naar deze computer.

### Stap 1: open je router

1. Typ in je browser `192.168.0.1` of `192.168.1.1`.
2. Meld je aan. Het wachtwoord staat vaak op een sticker onder of achter de router.
3. Zoek in het menu naar **Port forwarding**. Het kan ook *Poorten*, *NAT*, *Virtual server* of
   *Applicaties* heten, soms onder *Geavanceerd*.

### Stap 2: maak de regel

Unturned gebruikt **twee** poorten na elkaar. Maak een regel met precies dit:

| Veld | Wat je invult |
|---|---|
| Naam | `Unturned` |
| Protocol | **{protocol}** |
| Externe poorten (of *publieke poorten*) | `{poortbereik}` |
| Interne poorten (of *lokale poorten*) | `{poortbereik}` |
| IP-adres (of *apparaat*) | `{ip}` |

Kan je router maar één poort per regel aan? Maak dan twee regels: één voor `{poort}` en één voor
`{poort2}`, telkens met protocol **{protocol}**.

**Tip:** zoek in de router ook naar *DHCP-reservering* of *vast IP-adres* en kies deze computer
(`{ip}`). Anders kan je computer later een ander adres krijgen, en werkt de regel niet meer.

### Stap 3: geef je adres aan je vrienden

1. Ga naar [whatismyip.com](https://www.whatismyip.com). Het getal bij *My Public IPv4* is je
   **publieke adres**, bijvoorbeeld `81.82.83.84`.
2. Geef je vrienden dat adres en de poort `{poort}`.

Vanop je eigen computer lukt verbinden met je publieke adres vaak niet, ook als alles goed staat.
Laat het dus testen door een vriend.

**Werkt het niet?** Sommige providers delen één internetadres met meerdere klanten (dat heet
*CGNAT*). Dan werkt port forwarding niet, wat je ook instelt. Gebruik dan manier 1.

## Zo verbinden je vrienden

1. Open Unturned en kies **Play**, dan **Connect**.
2. Vul in:
   - bij **manier 1**: de Server Code in het eerste veld (*Host or Server Code*);
   - bij **manier 2**: je publieke adres in het eerste veld, en `{poort}` bij *Port*.
3. Heeft de server een wachtwoord? Vul het in bij *Password*.
4. Klik op **Connect**.

## Lukt het niet?

| Wat je vrienden zien | Wat je doet |
|---|---|
| De server verschijnt niet of de verbinding duurt eeuwig | Kijk of de server draait en klaar is. Bij manier 2: kijk de regel in je router na |
| *Lost connection to the server* meteen na verbinden | Bij manier 2: ook de tweede poort (`{poort2}`) moet doorgestuurd zijn |
| *Server running an older version* | Klik bij **Versie** op **Bijwerken en herstarten** |
| *Incorrect password* | Vraag het wachtwoord opnieuw na |
| Onder **Verbinden** staat de token als *Ongeldig* | Maak een nieuwe token (stap 1) en stel die in |
