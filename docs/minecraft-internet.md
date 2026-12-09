# Minecraft: vrienden laten meedoen via internet

<!-- Woorden tussen accolades, zoals {poort}, vult de webinterface in met de gegevens van jouw
server (open deze uitleg vanaf de pagina van de server, sectie Verbinden). -->

Vrienden op **jouw wifi** kunnen meteen meedoen met het adres `{adres}`.
Voor vrienden die **ergens anders** zitten, kies je één van de manieren hieronder.

**Weet je het niet? Neem manier 1.** Die werkt bijna altijd en je vrienden moeten niets installeren.

| | Moeilijkheid | Wat je vrienden moeten doen |
|---|---|---|
| **1. playit.gg** | Makkelijk | Niets, alleen een adres invullen |
| **2. Port forwarding** | Gemiddeld, je moet in je router | Niets, alleen een adres invullen |
| **3. Tailscale** | Makkelijk, maar voor iedereen | Zelf ook Tailscale installeren |

## Eerst: bepaal wie erop mag

Zet de **whitelist** aan, anders kan iedereen die het adres vindt op je server.

1. Start de server, open zijn pagina en ga naar **Wie mag erop?** ([naar die sectie]({serverpagina}#whitelist)).
2. Klik op **Whitelist aanzetten**.
3. Typ de Minecraft-naam van elke vriend en klik op **Toevoegen**. Vergeet jezelf niet.

## Manier 1: playit.gg (aanbevolen)

playit.gg is een gratis dienst die je server een adres op internet geeft. Je hoeft niets aan je
router te veranderen.

1. Ga naar [playit.gg](https://playit.gg) en klik op **Sign up**. Maak een account.
2. Klik op **Download** en kies jouw systeem (Windows of Linux). Installeer het programma op
   **deze computer**, waar de server draait, en start het.
3. Het programma toont een link. Open die, meld je aan en bevestig dat deze computer bij jouw
   account hoort.
4. Klik op de website van playit.gg op **Add Tunnel** (of *Create Tunnel*) en vul dit in:

   | Veld | Wat je invult |
   |---|---|
   | Tunnel type | **Minecraft Java** |
   | Local address | `127.0.0.1` |
   | Local port | `{poort}` |

5. Klik op **Add** (of *Create*). Je krijgt een adres, zoiets als `woord-woord.joinmc.link`.
   **Dat adres geef je aan je vrienden.**

Het programma van playit.gg moet blijven draaien zolang er gespeeld wordt.

## Manier 2: port forwarding

Je laat je router het verkeer voor Minecraft doorsturen naar deze computer. Er draait geen extra
programma, maar je moet één instelling in je router maken.

### Stap 1: open je router

1. Typ in je browser `192.168.0.1` of `192.168.1.1`.
2. Meld je aan. Het wachtwoord staat vaak op een sticker onder of achter de router.
3. Zoek in het menu naar **Port forwarding**. Het kan ook *Poorten*, *NAT*, *Virtual server* of
   *Applicaties* heten, soms onder *Geavanceerd*.

### Stap 2: maak de regel

Maak een nieuwe regel en vul precies dit in:

| Veld | Wat je invult |
|---|---|
| Naam | `Minecraft` |
| Protocol | **{protocol}** |
| Externe poort (of *publieke poort*) | `{poort}` |
| Interne poort (of *lokale poort*) | `{poort}` |
| IP-adres (of *apparaat*) | `{ip}` |

Bewaar de regel.

**Tip:** zoek in de router ook naar *DHCP-reservering* of *vast IP-adres* en kies deze computer
(`{ip}`). Anders kan je computer later een ander adres krijgen, en werkt de regel niet meer.

### Stap 3: geef je adres aan je vrienden

1. Ga naar [whatismyip.com](https://www.whatismyip.com). Het getal bij *My Public IPv4* is je
   **publieke adres**, bijvoorbeeld `81.82.83.84`.
2. Je vrienden verbinden met dat adres, een dubbele punt en de poort: `81.82.83.84:{poort}`.

Vanop je eigen computer lukt verbinden met je publieke adres vaak niet, ook als alles goed staat.
Laat het dus testen door een vriend, of met je gsm via 4G/5G (wifi uit).

**Werkt het niet?** Sommige providers delen één internetadres met meerdere klanten (dat heet
*CGNAT*). Dan werkt port forwarding niet, wat je ook instelt. Gebruik dan manier 1.

## Manier 3: Tailscale

Tailscale maakt een privénetwerk tussen jou en je vrienden. Niets staat open naar de rest van het
internet, maar **iedereen** moet Tailscale installeren. Handig voor een vaste groep vrienden.

1. Maak een gratis account op [tailscale.com](https://tailscale.com) en installeer Tailscale op
   deze computer.
2. Klik op het Tailscale-icoon: je computer heeft een adres dat met `100.` begint.
3. Ga naar de beheerpagina van Tailscale, kies bij **Machines** deze computer, klik op **Share**
   en stuur de uitnodiging naar je vrienden.
4. Je vrienden installeren Tailscale, aanvaarden de uitnodiging en verbinden met
   `<jouw 100-adres>:{poort}`.

## Zo verbinden je vrienden

1. Open Minecraft (Java Edition) en kies **Multiplayer**.
2. Klik op **Add Server**.
3. Vul bij *Server Address* het adres in dat je hen gaf en klik op **Done**.
4. Klik op de server en dan op **Join Server**.

## Lukt het niet?

| Wat je vrienden zien | Wat je doet |
|---|---|
| *Connection timed out* | Kijk of de server draait. Bij manier 2: kijk de regel in je router na. Bij manier 1: draait het programma van playit.gg? |
| *You are not white-listed on this server!* | De whitelist werkt: voeg hun Minecraft-naam toe |
| *Failed to verify username* | Ze moeten Minecraft spelen met een echt Microsoft-account |
| *Outdated client* of *Outdated server* | Hun Minecraft-versie verschilt van de server. Werk de server bij of laat hen hun spel bijwerken |
