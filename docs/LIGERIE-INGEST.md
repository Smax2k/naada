# Les Amis de la Ligerie : envoi des longues séances

Cloudflare refuse les requêtes trop grandes avant qu'elles n'atteignent le
Worker. Le refus `413` du MP3 de 126 364 032 octets du 30 novembre 2026 a été
confirmé dans les journaux CFNetwork ; URLSession l'a remonté comme une
déconnexion. Augmenter seulement le plafond du Worker ne règle donc pas ce cas.

Naada conserve le `PUT` existant pour les fichiers jusqu'à 100 000 000 octets.
Au-delà, sur cette destination uniquement, elle envoie l'original en parties
de 16 Mio, sans réencodage. La partie serveur doit être déployée avant de
distribuer le client.

## Contrat serveur dans `ligerie-crm`

- `POST /api/audios/ingest/:token/multipart` : mêmes métadonnées `X-Naada-*`
  que le `PUT`, plus `X-Naada-Size` (octets) et `X-Naada-Source-Id` (SHA-256).
  Sans corps. Retour `201 {"uploadId":"<ticket-base64url>"}` ou `200 {"item":…}`
  si ce contenu a déjà été importé.
- `PUT …/multipart/:uploadId/:partNumber` : bloc binaire, numérotation depuis
  1, 16 Mio sauf dernière partie ; retour `200 {"partNumber":1,"etag":"…"}`.
- `POST …/multipart/:uploadId/complete` : `{"parts":[{"partNumber":1,"etag":"…"}]}`.
  Finaliser l'objet R2 et créer une seule séance de relaxation **en attente**,
  comme le `PUT` classique. Retour `201 {"item":…}` ou `200 {"item":…}` en cas
  de répétition/dédoublonnage.
- `DELETE …/multipart/:uploadId` : annuler une session incomplète. Ne jamais
  supprimer un objet finalisé par cette route ; supprimer les sessions
  abandonnées via le cycle de vie R2.

Le Worker limite la taille totale à 2 Gio. Vérifier le jeton à chaque requête ;
lier le ticket opaque au jeton, à la clé
R2, à l'uploadId R2, à la taille et aux métadonnées d'origine. Limiter la taille
totale et la taille/position de chaque bloc ; vérifier la taille finale avant
l'insertion. Les petites séances et les outils d'import existants gardent leur
route actuelle.

## Recette de bout en bout

Tester l'envoi du MP3 original de plus de 100 Mo, sans réencodage, avec le
service réel de Naada. `Tests/NaadaUploadTests/LigerieUploadLiveTests.swift`
appelle directement `RemoteUploadService` (même session réseau et même requête
que l'application), sans lancer l'interface ni solliciter la capture.
Le test est désactivé par défaut ; l'activer avec `NAADA_LIVE_UPLOAD=1`,
`NAADA_ORIGINAL_MP3` (chemin) et, si connue, `NAADA_DURATION_SECONDS`.
Il lit le réglage de Naada dans le Trousseau, sauf si `NAADA_INGEST_URL`
est fourni via le coffre (jamais en clair).
Exécuter `swift test --filter LigerieUploadLiveTests`.

Vérifier la réception des parties et la finalisation, puis relire l'objet servi
par Relaxation et comparer son
SHA-256 au fichier local. Vérifier qu'une seule séance est visible et qu'elle
reste `pending`. Un test simulé, un dépôt administrateur ou un retour `200`
qui dédoublonne une séance déjà présente ne valide pas le transfert.

Le 30 novembre 2026, la version `0a0bbc8a-db75-4f7e-a30a-5117f918782f` du
Worker a reçu le MP3 original de 126 364 032 octets via ce test Swift, en
52 secondes. Un seul dépôt `pending` a été trouvé. Le SHA-256 du MP3 relu
depuis Relaxation est identique à celui du fichier local.
