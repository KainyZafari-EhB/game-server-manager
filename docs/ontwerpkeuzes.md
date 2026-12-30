# Ontwerpkeuzes

Per keuze: het probleem, de alternatieven, wat het werd en wat het nadeel is.

- **Deel 1** zijn keuzes die tijdens het bouwen veranderden, met de commit waarin je dat ziet.
- **Deel 2** zijn keuzes van bij het begin.

> ✏️ *Voor het indienen: de git-geschiedenis bewijst wat er veranderde, maar niet welke alternatieven ik zelf bekeek. Loop
> de tabellen na (vooral deel 2), schrap wat ik niet overwogen heb en vul mijn eigen redenen aan.*

# Deel 1: keuzes die onderweg veranderden

## 1. Geheugen: van vaste heap naar harde limiet naar groeimaximum

**Probleem.** Een Minecraft-server nam meteen een vaste heap van 2 GB; Unturned en Factorio hadden geen grens.

| Alternatief | Voordeel | Nadeel |
|---|---|---|
| Vaste heap | Voorspelbaar | Neemt alles meteen, ook op een lege server |
| Harde Docker-limiet (`--memory`) | Een server kan nooit te veel nemen | Bij de limiet beëindigt de kernel processen in de container ([Docker](https://docs.docker.com/engine/containers/resource_constraints/)) |
| **Heap die groeit tot een maximum** | Klein begin, geeft geheugen terug | Werkt alleen voor Java-games |

**Verloop.** Eerst bouwde ik de harde limiet (`f322e92`) en ik nam ze daarna terug (`96c55fc`): spelers hebben meer last
van een server die plots stopt dan van een drukke server.

**Nadeel.** Unturned en Factorio hebben geen bovengrens. Een geheugenlek daar kan de hele host raken.

## 2. Unturned-console: een eigen terminal in plaats van RCON

**Probleem.** De image start de server zonder terminal, en Unturned leest alleen commando's van een terminal. Een
standaardserver heeft geen RCON.

| Alternatief | Voordeel | Nadeel |
|---|---|---|
| `docker attach` | Ingebouwd in Docker | Werkte niet: de server krijgt `/dev/null` als invoer |
| RCON via een plugin | Bekend protocol | Extra software in elke server, die bij updates kan breken |
| **Wrapper die de server een terminal geeft** | Geen plugin nodig | Hangt af van hoe de image de server start |

**Resultaat.** Een wrapper voedt de terminal vanuit `/tmp/console.in` (`f4583ea`). Daardoor werkt ook `shutdown`:
met alleen een stopsignaal stopte Unturned zonder op te slaan.

## 3. Unturned: twee poorten in plaats van één

Eerst publiceerde ik één UDP-poort (`f4583ea`). Een echte speler vond de server wel, maar verloor meteen de verbinding.
Unturned gebruikt twee opeenvolgende poorten: een voor de serverlijst en een voor het spel
([documentatie](https://docs.smartlydressedgames.com/en/stable/servers/port-forwarding.html)). Sinds `879d867` kan een
poort in een profiel een andere volgen (`FollowsPort`), zodat een tweede server 27017/27018 krijgt en niet 27016.

**Les.** Pas een test met een echte speler toonde de fout.

## 4. Knoppen in plaats van commando's typen

De console was er eerst. Commando's met de juiste syntax en item-ID's bleken te moeilijk voor de doelgroep, dus kwamen er
knoppen (`6e3510f`) die als data in het profiel staan. De itemlijst was eerst een `<datalist>` van de browser. Veel
gsm's tonen die slecht of niet, dus werd het een eigen zoeklijst (`94dc020`). Nadeel: meer eigen JavaScript om te
onderhouden.

## 5. Een server die draait maar niet antwoordt

Eerst telde alleen een draaiende container met een klaar-regel in de log. Een bevroren server lijkt dan nog altijd gezond.

| Alternatief | Voordeel | Nadeel |
|---|---|---|
| Alleen container en klaar-regel | Werkt voor elke game | Ziet een bevroren server niet |
| Poort testen | Eenvoudig | UDP geeft geen bevestiging dat er iemand luistert |
| **Steam-query (A2S)** | De game zelf antwoordt, met het aantal spelers | Alleen voor games die het ondersteunen |

Sinds `1074692` stelt de monitor de vraag vanaf de host zelf, zodat er geen firewall tussen zit. Eén gemist antwoord
telt niet; pas na meerdere rondes herstart hij. Voor Minecraft en Factorio geldt nog de eerste, zwakkere controle.

## 6. Gelijktijdige acties: vergrendeling per server

**Probleem.** De monitor las een serverbestand, wachtte seconden op de hosts en schreef daarna zijn oude kopie terug. Zo
kon hij een server herstarten die je net gestopt had.

| Alternatief | Voordeel | Nadeel |
|---|---|---|
| Eén vergrendeling voor alles | Heel eenvoudig | Een trage back-up blokkeert alle servers |
| Database met transacties | Bewezen oplossing | Extra afhankelijkheid voor een handvol servers |
| **Bestandsvergrendeling per server** | Werkt over threads en processen heen; het besturingssysteem ruimt ze op na een crash | Je mag dezelfde vergrendeling niet twee keer nemen |

Opgelost in `2a7cb75`, samen met veld-per-veld bijwerken en een stop die eerst genoteerd wordt.

## 7. De poort van de webinterface: 8765 in plaats van 8080

Steam luistert op `[::1]:8080`. Browsers proberen voor `localhost` eerst IPv6 en kwamen dus bij Steam terecht. Sinds
`571630a` is 8765 de standaard en controleert het script vooraf zowel IPv4 als IPv6.

# Deel 2: keuzes van bij het begin

## 8. Hosts aansturen: PowerShell Remoting

| Alternatief | Voordeel | Nadeel |
|---|---|---|
| Docker op afstand (`docker context`) | Geen PowerShell op de host nodig | Alleen Docker: geen vrij RAM, schijf of gebruikte poorten. Zonder TLS of SSH is de toegang [onbeveiligd](https://docs.docker.com/engine/security/protect-access/) |
| Eigen agent op elke host | Kan zelf bewaken als de beheercomputer uit staat | Op elke host installeren, updaten en beveiligen |
| Ansible | Volwassen, veel modules | De beheercomputer kan geen Windows zijn |
| **PowerShell Remoting** | Standaard, met aanmelding; één manier voor SSH en WinRM | Scripts op de host moeten zelfstandig zijn en in 5.1 werken |

**Gevolg.** Alle code voor de hosts staat in één bestand, `HostScripts.ps1`, en een test controleert dat ze geen
modulefuncties aanroept.

## 9. Gameservers in Docker

| Alternatief | Voordeel | Nadeel |
|---|---|---|
| Rechtstreeks op de host installeren | Geen extra laag | Per game en besturingssysteem anders; resten na verwijderen |
| Een virtuele machine per server | Sterkste isolatie | Veel geheugen en schijf per server |
| Kubernetes | Herstart en verdeelt zelf | Een cluster beheren is zwaarder dan het probleem |
| **Docker** | Per game één image, schoon verwijderen | Windows heeft Docker Desktop met WSL 2 nodig |

## 10. Herstarten: eigen monitor en niet `--restart always`

Docker kan een gestopte container zelf herstarten
([documentatie](https://docs.docker.com/reference/cli/docker/container/run/)). Dat is eenvoudiger, en het werkt ook als
de beheercomputer uit staat. Maar een crash zou onzichtbaar blijven: geen log, geen melding, en geen verschil tussen
"net gecrasht" en "blijft crashen". Daarom staat Docker op `--restart no`. De monitor vergelijkt de gewenste toestand met
de echte, herstart hoogstens 3 keer in 30 minuten en geeft daarna een fout. Nadeel: zonder draaiende monitor is er geen
herstel.

## 11. Opslag: JSON- en CSV-bestanden

Een database (bv. SQLite) geeft transacties en snelle zoekopdrachten, maar is een extra afhankelijkheid. Bestanden kun je
lezen, vergelijken en met de hand herstellen, en dat volstaat voor enkele hosts. De prijs is dat ik gelijktijdigheid zelf
moest oplossen (keuze 6). Met honderden servers of meerdere beheercomputers zou ik een database nemen.

## 12. Games als data

Per game een script schrijven geeft de meeste vrijheid, maar dan is elke nieuwe game een codewijziging met eigen fouten.
Een `.psd1`-profiel bevat alleen data. Factorio toonde dat het werkt: die game kwam erbij zonder codewijziging
(`ba3d12a`). Nadeel: het profielformaat groeide mee met elke uitzondering, vooral door Unturned.

## 13. Webinterface met Pode

| Alternatief | Voordeel | Nadeel |
|---|---|---|
| ASP.NET of Node.js met een API | Meer mogelijkheden | Een tweede taal en een extra laag boven de module |
| Desktopvenster (WPF) | Geen webserver nodig | Alleen Windows, niet op een gsm |
| **Pode** | PowerShell, dus elke route roept gewoon een cmdlet aan | Kleinere gemeenschap; HTML bouw ik zelf |

Regel: de webinterface heeft geen eigen logica. Alles wat in de browser kan, kan ook in PowerShell.

## 14. Back-ups naar een andere host: via de beheercomputer

Rechtstreeks kopiëren tussen hosts (`scp`, een gedeelde map) is sneller, maar dan moeten hosts elkaar kunnen bereiken en
sleutels van elkaar hebben. Nu reist het bestand in stukken van 8 MB via de beheercomputer (`ee4b435`). Pas als de
SHA-256 klopt, krijgt het zijn echte naam. Nadeel: alles gaat twee keer over het netwerk, dus grote werelden duren lang.
