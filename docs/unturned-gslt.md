# Unturned: Steam login token (GSLT) instellen

Een **Steam Game Server Login Token (GSLT)** laat je Unturned-server inloggen bij Steam.

| | Zonder token | Met token |
|---|---|---|
| Spelers in hetzelfde netwerk (IP + poort) | ja | ja |
| Vrienden over het internet (Server Code) | **nee** | ja, zonder port forwarding |
| Server Code | verandert bij elke start | blijft hetzelfde |
| Zichtbaar in de serverlijst van Unturned | nee | ja |

Dat "zonder token kan niemand over het internet verbinden" zegt de server zelf in zijn log:
`Steam Game Server Login Token (GSLT) not set … Cannot be joined over the Internet`.

Elke server heeft een **eigen** token nodig, en de token hoort bij **jouw** Steam-account.
De Game Server Manager kan er dus geen meeleveren: iedere gebruiker maakt zijn eigen token.

## Een token maken

1. Ga naar <https://steamcommunity.com/dev/managegameservers> en meld je aan met je Steam-account.
2. Vul bij **App ID** `304930` in. Dat is Unturned zelf, **niet** `1110390` (de dedicated-server-app).
3. Vul bij **Memo** iets herkenbaars in, bijvoorbeeld de naam van je server.
4. Klik op **Create**. In de tabel verschijnt een **Login Token** van 32 tekens: kopieer die.

Steam maakt alleen tokens voor accounts die niet beperkt ("limited") zijn en in orde zijn;
de voorwaarden staan op dezelfde pagina.

## De token instellen

**Webinterface**
- Bij een nieuwe server: veld *Steam login token (GSLT)* op de pagina **Nieuwe server**.
- Bij een bestaande server: open de server, sectie **Verbinden**, plak de token en klik op
  *Instellen en herstarten*.

**PowerShell**
```powershell
# bij het aanmaken
New-GameServer -Name vrienden -Game unturned -HostName local -LoginToken (Read-Host -AsSecureString 'GSLT')

# later instellen of vervangen (herstart de server meteen)
Set-GameServerLoginToken vrienden -LoginToken (Read-Host -AsSecureString 'GSLT') -Restart

# verwijderen
Set-GameServerLoginToken vrienden -Clear -Restart
```

De module schrijft de regel `GSLT <token>` in `Servers/Default/Server/Commands.dat` van de server.
De token zelf komt niet in de logs en niet in het serverbestand van de module.

## Controleren of het werkt

```powershell
Get-GameServerJoinInfo vrienden
```

- `ServerCode` toont de code die je aan vrienden geeft.
- `LoginTokenValid` is `False` als Steam de token weigert. Een verkeerde token blokkeert de server
  **volledig**: hij blijft op Steam wachten en laadt de map niet, ook niet voor spelers in je netwerk.
  Stel dan een juiste token in of verwijder hem.

In de webinterface staat dit allemaal op de pagina van de server, onder **Verbinden**.

## Verbinden als speler

In Unturned: **Play → Connect** en vul bij *Host or Server Code* de Server Code in.
In hetzelfde netwerk kan het ook met het IP-adres en de poort (bv. `192.168.0.185`, poort `27015`).

## Veiligheid

Houd de token geheim: iemand met jouw token kan een server op jouw naam draaien.
Uitgelekt? Klik op de Steam-pagina op **Regenerate** en stel de nieuwe token in.

Meer info: [officiele uitleg van Unturned](https://docs.smartlydressedgames.com/en/stable/servers/game-server-login-tokens.html).
