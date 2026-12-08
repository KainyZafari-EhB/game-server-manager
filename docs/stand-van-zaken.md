# Tussentijdse stand van zaken – Game Server Manager

8 december 2026 · Kainy Zafari

## Samenvatting

Het MVP uit het projectvoorstel is volledig gebouwd en getest. Van de extra's zijn er twee af en één gedeeltelijk. Wat nog rest, is testen met echte spelers via internet en op Windows.

|  | Stand |
| --- | --- |
| MVP | 18 van 18 punten gebouwd |
| Extra's | 2 af, 1 deels, 7 niet begonnen |
| Tests | 496 Pester-tests, allemaal geslaagd |
| Code | PowerShell-module met 41 cmdlets, webinterface met Pode |

## MVP

Elk onderdeel uit het voorstel werkt zoals beschreven, op één punt na: Minecraft heeft geen serverwachtwoord, dus daar bepaalt een whitelist wie erop mag.

| Onderdeel | Wat er nu is |
| --- | --- |
| Hosts | Hosts in een CSV-bestand, verbonden via WinRM of SSH. Acties lopen op alle hosts tegelijk. Voor een nieuwe server controleert de tool RAM, CPU en schijfruimte |
| Servers | Installeren, starten, stoppen en verwijderen van Minecraft en Unturned. Meerdere servers per host, met vrije poorten die de tool zelf controleert. Wachtwoord (Unturned) of whitelist (Minecraft) |
| Back-ups | Automatische saves (standaard elke 15 minuten), geplande back-ups (elke 6 uur, de laatste 7 bewaard) en restore naar een gekozen back-up |
| Monitoring | Healthcheck op container en klaar-regel. Status draait, gestopt, gecrasht of hersteld. Automatische herstart, maximaal 3 keer in 30 minuten |
| Logging en rapporten | JSON-logs per host met rotatie, met de gebruiker bij elke actie. Dagelijks HTML-rapport met uptime, crashes, herstarts en back-ups |
| Algemeen | Configuratie buiten de repository, aangemaakt bij het eerste gebruik. Webinterface met login |

## Extra's

Zoals gepland kwamen de extra's pas na de kern.

- **Af:** centrale logs met filter in de webinterface, en integratietests met echte Docker.
- **Deels:** de debugconsole. Commando's sturen en het antwoord zien werkt, en er zijn knoppen voor veelgebruikte commando's. Live serveroutput ontbreekt.
- **Niet begonnen:** healthcheck via Steam-query, updates met rollback, Discord-meldingen, grafieken van CPU en RAM, back-ups naar een andere host, servers verplaatsen, extra games.

## Afwijkingen van het voorstel

De architectuur bleef zoals gepland. De meeste aanpassingen kwamen van Unturned, dat in Docker minder gangbaar is (dat stond al als zwakte in de SWOT).

1. **Unturned gebruikt twee UDP-poorten.** Met één poort verloren spelers meteen de verbinding; dat bleek bij een test met een echte speler.
2. **De Unturned-console werkt zonder RCON.** Een standaardserver heeft geen RCON, dus de tool stuurt commando's naar de console van de container.
3. **Unturned via internet vraagt een Steam login token.** De tool beheert die token, legt uit hoe je er een maakt en herkent een ongeldige token.
4. **Minecraft krijgt een whitelist in plaats van een wachtwoord.** Minecraft kent geen serverwachtwoord.
5. **Knoppen naast de console.** Commando's typen met de juiste syntax en item-ID's bleek te moeilijk voor de doelgroep.
6. **Een eenvoudiger formulier voor een nieuwe server.** Het eerste formulier toonde te veel tegelijk; nu gaat het in drie stappen.
7. **De tweede host is gesimuleerd.** Er was geen tweede pc; de tests gebruiken een container met eigen Docker, SSH en PowerShell.

## Testing

Alle 496 Pester-tests slagen, en PSScriptAnalyzer vindt geen waarschuwingen of fouten.

| Soort | Aantal | Wat ze controleren |
| --- | --- | --- |
| Unit tests | 446 | Elke functie heeft een eigen test; een extra test bewaakt dat. Docker en Remoting zijn nagebootst |
| Integratietests | 50 | Met echte Docker: Minecraft, Unturned, de webinterface over HTTP en een tweede host via SSH |

De scripts die op de hosts draaien, zijn ook gecontroleerd op Windows PowerShell 5.1. Verbinden met Unturned is met de hand getest met een echte speler op hetzelfde netwerk.

## Wat nog openstaat

Er komen geen nieuwe functies meer bij. Wat rest, is testen in situaties die niet automatisch na te bootsen zijn.

- [ ] Minecraft met de hand testen in de webinterface
- [ ] Met een vriend via internet verbinden: Unturned met token en Server Code, Minecraft via Tailscale of port forwarding
- [ ] De knop *Item geven* proberen met een echte speler
- [ ] De module en een host via WinRM testen op Windows
- [ ] De docent toegang geven tot de repository en versie v1.0 markeren

## Gebruik van AI

Een groot deel van de code en de tests is geschreven met Claude Code (Anthropic), een AI-assistent die in de terminal werkt. Ik bepaalde wat er gebouwd werd en in welke volgorde, zoals in het voorstel. Ik testte het resultaat met echte servers en spelers, en stuurde bij waar het niet goed was.
