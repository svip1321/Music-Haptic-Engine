# Music Haptic Engine

[🇨🇳 简体中文](README.zh.md) · [🇬🇧 English](README.en.md) · [🇯🇵 日本語](README.ja.md) · [🇰🇷 한국어](README.ko.md) · [🇪🇸 Español](README.es.md) · [🇫🇷 Français](README.fr.md)

> Pour que la musique ne soit pas seulement entendue, mais aussi ressentie.
>
> Version : 1.0.42 (Build 42) | Crédits de publication : 粗糙的鹿包 (Clumsy Fawn) et ChatGPT (collaboration par IA au développement et à la documentation)

> Au démarrage à froid, les titres locaux sont indexés et les pochettes enregistrées du premier écran décodées avant l'affichage des cartes ; seuls les titres sans pochette utilisent un espace coloré. La durée de ligne sous-estimée est corrigée lorsque la ligne suivante la confirme, sans modifier aucun horodatage de mot original. Les paroles en plein écran conservent uniquement le verrou fixe à droite ; le bouton Plus et son menu sont supprimés. La correspondance automatique, la reprise réseau et la correspondance manuelle restent inchangées.

> La correspondance automatique se poursuit titre par titre sans attendre les transitions visuelles. Seule la pochette en cours affiche un anneau natif de la couleur du thème, solidaire de son mouvement, avec apparition et disparition fluides. Aucun rafraîchissement SwiftUI par image ni fréquence fixe ; les appuis courts et longs restent inchangés.

> La correspondance automatique privilégie QQ Music, puis les repères temporels originaux de mots ou groupes d’autres sources correspondantes, puis les paroles synchronisées par ligne de NetEase. Les pochettes sont vérifiées indépendamment chez QQ, NetEase et des sources de secours fiables ; la correspondance manuelle reste inchangée. Les fermetures japonaises de durée nulle et les groupes horodatés valides ne sont plus rejetés à tort ; les impulsions suivent les attaques vocales observées.
>
> Music Haptic Engine (nom affiché sous iOS : 触感引擎) est une démonstration technique de l’implémentation haptique musicale, de l’expérience tactile et de ses commandes interactives. L’interface graphique utilise l’audio local pour expérimenter et vérifier l’haptique. Elle n’inclut ni morceaux commerciaux, ni paroles, ni pochettes, ni poids de modèles. Ces sources sont destinées à la consultation et au développement.


Dans **Réglages → Affichage et langue → Couleur du thème**, choisissez Violet fumé (par défaut `#907DB6`), Rouge (`#EC4949`), Vert jade, Bleu brume ou Rose poudré. Un échantillon de couleur précède chaque nom et une coche apparaît à droite de l'option sélectionnée. Le choix est conservé indépendamment du mode clair/sombre et actualise les commandes et bandes de stockage sans redémarrer la lecture. Les arrière-plans fluides des pochettes et les couleurs d’état restent indépendants.


L’icône de l’écran d’accueil suit le thème grâce aux icônes alternatives Icon Composer, tout en conservant les traits blancs et les couches de verre ; l’apparence transparente ou teintée reste contrôlée par iOS. Les pochettes des pistes suivantes et précédentes sont préparées à l’avance et une pochette ou une image neutre est publiée avec les métadonnées de l’écran verrouillé.

## Captures d’écran de l’application

| Accueil : audio local et commandes interactives haptiques | Réglages : affichage et langue, retour haptique (interface en japonais) |
| --- | --- |
| <a href="docs/screenshots/home.png"><img src="docs/screenshots/home.png" width="300" alt="Accueil"></a> | <a href="docs/screenshots/settings.png"><img src="docs/screenshots/settings.png" width="300" alt="Réglages"></a> |

Fichiers HEIC originaux fournis par le publieur : [IMG_8431.HEIC](docs/screenshots/original/IMG_8431.HEIC) · [IMG_8432.HEIC](docs/screenshots/original/IMG_8432.HEIC)

Les captures illustrent l’interface. Les pochettes et titres visibles appartiennent à leurs titulaires respectifs ; aucune pochette séparée ni musique commerciale n’est fournie. Vérifiez les droits de représentation applicables avant de redistribuer publiquement les captures.

## 1. Quel problème le projet cherche-t-il à résoudre ?

Le cœur de Music Haptic Engine n'est pas l'agrégation de plateformes musicales, mais la **conversion de la musique en cours de lecture en retour haptique reflétant la hauteur des notes, l'intensité, le rythme, le placement des sons prononcés et la distinction entre voix et accompagnement**.

- Sans modèle, le retour haptique est piloté par le signal PCM du son lu localement et par les informations temporelles déjà présentes dans les paroles.
- Avec un modèle de séparation vocale approprié, la voix peut être isolée d'un enregistrement, de manière à analyser séparément le chant et l'accompagnement et à produire des pistes pour le mode chant.
- Avec un modèle d'alignement SOFA, les paroles connues peuvent être alignées sur les sons effectivement prononcés ; le retour haptique des paroles est ainsi calibré caractère par caractère ou phonème par phonème, sans déclarer artificiellement alignés des caractères dépourvus d'indices acoustiques.
- Les effets haptiques sont planifiés au moyen d'Apple Core Haptics et suivent le temps réel du lecteur, et non le défilement de la page de paroles ou les animations visuelles.

Le projet est destiné aux fichiers musicaux et aux modèles locaux. La lecture de base ne nécessite pas l’installation des quatre modèles linguistiques. La recherche publique de paroles et de pochettes est une aide facultative.

## 2. Démarrage rapide

1. Installez un IPA adapté à votre appareil et correctement signé. Lors du premier démarrage, lisez les conditions d'utilisation de l'application.
2. Ouvrez l'application « Fichiers » intégrée à l'iPhone → Parcourir → **Sur mon iPhone → 触感引擎**.
3. Placez votre musique locale acquise légalement dans le dossier « 音乐 ». Vous pouvez aussi revenir dans l'application et appuyer longuement sur un emplacement vide de l'accueil pour importer de la musique.
4. Revenez dans l'application : le dossier musical est analysé et les morceaux disponibles s'affichent. Une bibliothèque vide présente par défaut huit emplacements, mais après importation le nombre de morceaux n'est pas limité à huit.
5. Touchez un morceau pour lancer la lecture. Dans Réglages → Retour haptique, activez le retour haptique musical et vérifiez les trois commandes souhaitées : voix, accompagnement et rythme. L'intensité rythmique peut être réglée sur faible, moyenne ou forte.
6. Si vous souhaitez séparer les pistes vocales ou calibrer les paroles caractère par caractère, installez d'abord les modèles correspondants dans le dossier « model », puis vérifiez les fichiers et lancez l'autotest dans Réglages → Gestion des modèles.
7. Un appui long sur un morceau de l'accueil permet d'associer manuellement les paroles, d'associer une pochette, de générer les pistes voix et accompagnement avec Kim, et de procéder à l'alignement par modèle. Même si des paroles ou une pochette existent déjà, vous pouvez les associer à nouveau manuellement.

Attention : vous devez disposer des droits nécessaires sur les fichiers musicaux et les paroles d'origine. Le projet ne distribue pas de morceaux commerciaux de test et déconseille de publier avec le code source des morceaux achetés pour un usage personnel.

**Téléchargement de l’archive de modèles :** Cette version réutilise l’archive de la première publication. Si vous l’avez déjà, il est inutile de la télécharger à nouveau. Ouvrez [v1.0.21 Release (archive de modèles)](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.21), sélectionnez `HapticEngine-Models.zip` dans Assets, vérifiez le SHA-256 de la section 2.1, puis décompressez et importez les fichiers selon la section 4. L’utilisation et la redistribution de chaque poids restent soumises à sa licence.

### 2.1 Vérification de l’intégrité des téléchargements (SHA-256)

Les SHA-256 des deux fichiers de téléchargement originaux ci-dessous ont été recalculés sur la machine de développement et correspondent aux empreintes fournies par le publieur. Une fois les téléchargements terminés, exécutez les commandes suivantes dans le répertoire contenant les fichiers et comparez caractère par caractère les 64 chiffres hexadécimaux avec le tableau (la casse est indifférente). En cas de différence, n’installez, n’extrayez et n’importez pas le fichier ; procurez-vous-le à nouveau via un canal fiable du publieur. SHA-256 vérifie l’égalité des octets avec une référence fiable, pas la signature du code, l’authenticité de l’auteur ou une autorisation de redistribution des modèles. Une nouvelle signature ou compression modifie l’empreinte. L’archive des modèles n’est pas distribuée avec ce paquet source ; le publieur est responsable de la mise à disposition des fichiers de version. Après extraction, vérifiez également les empreintes individuelles des modèles à la section 4.

| Fichier | Nombre exact d’octets | SHA-256 |
| --- | ---: | --- |
| Music-Haptic-Engine-Demo-1.0.42.ipa | 36,277,399 | 0e6d9d951144fd68d1cfe10cc2782f5bf7d66e910e7dec407a4467a429b41f5d |
| 触感引擎Models.zip / HapticEngine-Models.zip | 1,598,407,264 | aa3b146f665886ac02317f9c013d6a86d2fbb03bb0f72e06e7dcff053beef7d5 |

Les deux noms de l’archive de modèles désignent un contenu strictement identique. Si vous téléchargez HapticEngine-Models.zip sous son nom ASCII, remplacez le nom chinois original par celui-ci dans les commandes ci-dessous. Les deux partagent le même SHA-256. Cette vérification porte uniquement sur le contenu des fichiers ; leur disponibilité dépend des fichiers effectivement répertoriés sur la page Releases.

**macOS:**

```sh
shasum -a 256 "Music-Haptic-Engine-Demo-1.0.42.ipa" "触感引擎Models.zip"
```

**Linux:**

```sh
sha256sum "Music-Haptic-Engine-Demo-1.0.42.ipa" "触感引擎Models.zip"
```

**Windows PowerShell:**

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath "Music-Haptic-Engine-Demo-1.0.42.ipa", "触感引擎Models.zip"
```

## 3. Fichiers, chemins d'exécution et règles d'importation

### 3.1 Seul répertoire correct accessible à l'utilisateur

Dans le gestionnaire de fichiers iOS :

    我的 iPhone/
      触感引擎/
        音乐/
          曲目.mp3
          曲目.lrc
          曲目.jpg
          其他目录/
            另一首.flac
        model/
          Kim_Vocal_2.onnx
          UVR_MDXNET_9482.onnx
          SOFA-zh.onnx
          SOFA-zh-config.json
          SOFA-ja.onnx
          SOFA-ja-config.json
          SOFA-ko.onnx
          SOFA-ko-config.json
          SOFA-en.onnx
          SOFA-en-config.json
          SOFA-en-dictionary.txt

« 音乐 » est en chinois, « model » en anglais et en minuscules. Les modèles doivent être placés directement sous model, sans ajouter le dossier racine issu de la décompression de l'archive téléchargée. Il n'est pas nécessaire d'installer les modèles des langues inutilisées. Décompressez les fichiers localement dans l'application Fichiers et attendez la fin de la copie avant l'autotest ; un fichier iCloud Drive qui n'a pas encore été téléchargé ne se trouve pas pour autant dans les documents de l'application.

### 3.2 Répertoires internes du bac à sable iOS

L'application possède son propre Bundle ID, com.lubao.musichapticspreview. Après l'installation, le système attribue un UUID au conteneur ; aucun chemin absolu fixe n'est utilisé. Il ne faut donc pas coder en dur l'UUID situé sous /var/mobile/....

| Utilisation | Emplacement relatif |
| --- | --- |
| Musique de l'utilisateur | Documents/音乐 |
| Modèles de l'utilisateur | Documents/model |
| État du lecteur et données persistantes de l'application | Library/Application Support/com.lubao.musichapticspreview/ |
| Cache général reconstructible | Library/Caches/com.lubao.musichapticspreview/ |
| Résultats de l'alignement | Documents/lyric/aligned/ |
| Cache des pistes séparées | Library/Caches/MusicSingingStems/ |
| Données de traitement temporaires non persistantes | temporaryDirectory fourni par le système |

L'implémentation réelle des chemins de fichiers se trouve dans Core/Storage/HapticEnginePaths.swift, HapticEngineDirectories.swift, HapticEngineUserFolders.swift et Core/HapticEngineIdentity.swift. La version 1.0.21 a supprimé les lectures de secours dans l'ancien répertoire d'état du lecteur ainsi que les répertoires temporaires portant l'ancien nom. L'application charge les modèles uniquement depuis son propre répertoire model ; elle n'est pas compatible avec les répertoires de modèles des autres applications. Les anciens identifiants internes du projet ne correspondent pas aux chemins d'exécution réels.

Le partage de fichiers iOS repose sur UIFileSharingEnabled et LSSupportsOpeningDocumentsInPlace dans Info.plist. Si le répertoire n'apparaît pas encore, lancez d'abord l'application une première fois, puis revenez dans Fichiers et vérifiez que vous vous trouvez dans « Sur mon iPhone » plutôt que dans iCloud Drive.

### 3.3 Musique, paroles et pochettes

L'application prend en charge les principaux formats locaux que le système peut décoder, par exemple MP3, FLAC, WAV, AAC/M4A, ALAC, AIFF et CAF. La disponibilité de certains conteneurs OGG, Opus, WMA ou APE dépend des capacités de décodage réelles du système ; leur seule extension ne garantit pas la lecture. Lors de l'importation, veillez à ce que le fichier audio source soit légal et complet, et ne prenez pas un téléchargement inachevé ou un conteneur chiffré pour un fichier audio ordinaire.

Les fichiers audio peuvent contenir des métadonnées natives ainsi que des pochettes ou paroles intégrées. Les fichiers LRC et les images ayant le même nom de base peuvent être placés à côté du fichier audio. Les paroles locales existantes et les associations manuelles sont prioritaires. L'association automatique en ligne complète les contenus manquants ; un appui long permet toujours d'effectuer une nouvelle association. L'association automatique vérifie notamment le titre, l'artiste, la version et la durée. En cas d'échec de l'interface réseau, les données locales sont conservées ; aucun morceau n'est téléchargé automatiquement.

Les informations temporelles déjà présentes dans un fichier LRC peuvent servir de limites initiales à l'alignement. Une fois validée, la sortie du modèle fournit des repères temporels et des retours haptiques plus précis, caractère par caractère. Un simple changement de nom de fichier ne permet pas de mélanger les paroles et les pistes vocales de différents enregistrements.

## 4. Installation et vérification des modèles

Les modèles ne sont pas inclus dans l'IPA. Le programme reconnaît un ensemble limité de versions de modèles connues et vérifie leur taille et leur SHA-256 ; n'importe quel fichier ONNX/CKPT renommé ne pourra donc pas être exécuté. D'autres fichiers de modèles détectés peuvent être affichés dans la liste, sans que cela signifie que leur inférence est prise en charge. Vous devez obtenir les modèles correspondant aux tableaux ci-dessous ainsi que les autorisations nécessaires. Si la source propose une autre version, ne changez pas son nom de fichier pour la faire passer pour compatible.

### 4.1 Modèles de séparation vocale

| Modèle | Nom du fichier | Taille exacte en octets | SHA-256 |
| --- | --- | ---: | --- |
| Kim Vocal 2 (par défaut, modèle imposé pour la séparation des pistes du mode chant) | Kim_Vocal_2.onnx | 66,759,214 | ce74ef3b6a6024ce44211a07be9cf8bc6d87728cc852a68ab34eb8e58cde9c8b |
| UVR 9482 (séparation facultative pour l'alignement) | UVR_MDXNET_9482.onnx | 29,704,436 | f4f365207c56deb115bceedff3ad8fe98a751c745f9e370cecec6226b8b47184 |

Kim permet de générer des pistes voix et accompagnement vérifiées ; 9482 constitue une option distincte de séparation vocale. Le modèle de séparation utilisé pour l'alignement des paroles peut être choisi indépendamment ; les pistes de chant Kim existantes ne sont pas remplacées lorsqu'on change de modèle. Les poids doivent provenir de sources légitimes. La liste des fichiers et leur vérification proviennent de MusicModelAssets.swift. Voir le projet UVR : https://github.com/Anjok07/ultimatevocalremovergui .

### 4.2 Modèles SOFA d'alignement phonème par phonème

Chaque langue nécessite un fichier ONNX et un fichier de configuration JSON associé. L'anglais requiert en plus un dictionnaire de prononciation distinct. Le programme vérifie le SHA-256 des poids, celui de la configuration, les champs de configuration et le vocabulaire. Ces modèles servent à aligner la prononciation des paroles connues ; ils ne constituent pas un système ASR généraliste de transcription ou de traduction de n'importe quelle musique.

| Langue | Fichier de poids | Fichier de configuration | Taille exacte des poids en octets |
| --- | --- | --- | ---: |
| Chinois zh | SOFA-zh.onnx | SOFA-zh-config.json | 406,668,551 |
| Japonais ja | SOFA-ja.onnx | SOFA-ja-config.json | 406,664,911 |
| Coréen ko | SOFA-ko.onnx | SOFA-ko-config.json | 406,665,951 |
| Anglais en | SOFA-en.onnx | SOFA-en-config.json | 406,660,751 |

| Langue | SHA-256 des poids | SHA-256 de la configuration |
| --- | --- | --- |
| zh | 5991ed32ab0e04078afe387fa44fe98f0b5c0aef7c0004da5f8afa86040e9bb4 | ac298de968d2ed72f3939077caa83d512ae2a2cb57620dc01e22a9a944003473 |
| ja | 9a8539e9544b490285ffdccf8f4ebd24b6ad7923f104d49bfca07b6f901acad6 | 8b86841adf2abbd90fd80f875485b46a80453a2ffacb7797399e4b716e3a68eb |
| ko | 25560f98ffdc9bfb1d7127e8342482b9500c7d059ae83b00faa5fdb7fa8d364f | bcd30a3d38d6e10a207d50d90a0363892600429eca8c0f4a1a14755927443ec5 |
| en | df6f21baf49e6486b42526aed344672f4a3731092534f1050a4dccc557b8ae01 | de1ae854ce2425fce52c41b3386d0a1b0497742a2d4e8b6b2a94521512f38d95 |

Dictionnaire anglais SOFA-en-dictionary.txt : 3,377,531 octets ; SHA-256 : 1b2a52ac559169196cb7cdfd3edcfe3947d37ec6a28a6ec281abac838331439c. Le fichier de configuration doit être le résultat de la conversion correspondante ; n'importe quel JSON portant le même nom ne peut pas le remplacer. Ses paramètres sont décrits notamment par schemaVersion, language, sampleRate, hopLength, scaleFactor, vocabularySize et phonemes.

Voir le projet SOFA d'origine : https://github.com/qiuqiao/SOFA ; la provenance des poids et les licences correspondantes dépendent du fournisseur de chaque version. Le format d'origine des modèles en amont ne répond pas nécessairement directement aux exigences de ce projet en matière de modèles ONNX et de vocabulaire. Les conditions réellement vérifiées par le programme sont celles de MusicModelRuntime.swift et MusicEnglishPronunciation.swift.

### 4.3 Autotest, espace disponible et erreurs fréquentes

Accédez à Réglages → Gestion des modèles → Vérifier les fichiers locaux, puis exécutez pour chacun l'autotest d'inférence sur l'appareil. L'autotest utilise des entrées numériques synthétiques et ne lit aucun morceau. Il vérifie si le modèle spécifié peut être chargé et produit une sortie d'inférence élémentaire ; cela ne prouve pas l'alignement précis de toute musique réelle.

- Modèle introuvable : vérifiez la structure des répertoires, le nom exact du fichier et si celui-ci a été téléchargé localement.
- Configuration ou dictionnaire manquant : vérifiez que tous les fichiers requis pour la langue concernée sont présents simultanément.
- Taille du fichier ou empreinte non conforme : vérifiez à nouveau la version, sans contourner la validation.
- Échec de l'autotest du modèle : consultez le diagnostic et vérifiez la version correcte de la conversion ONNX, la prise en charge par l'environnement d'exécution et l'intégrité des fichiers.
- La séparation et l'alignement dépendent fortement de la mémoire, de l'espace de stockage disponible et des performances de l'appareil. Les poids des quatre langues représentent environ 1.63 GB (auxquels s'ajoutent les modèles de séparation, les configurations, le dictionnaire et les caches de pistes séparées). Il est recommandé de conserver suffisamment d'espace supplémentaire.
- Interruption de l'alignement : la mise en pause et la reprise sont possibles ; de retour au premier plan, le traitement reprend à partir d'un point de contrôle valide. Les résultats temporels déjà confirmés ne sont pas retraités inutilement. Fermer l'application peut arrêter les tâches en cours ; vérifiez les tâches et les journaux après sa réouverture. Il ne faut pas promettre l'exécution inconditionnelle d'une nouvelle inférence en arrière-plan sous iOS.

## 5. Principes du retour haptique et intégration du code source

### 5.1 Flux de données

    Audio local légal → Décodage/sortie PCM du lecteur
              ├── Audio lui-même → Énergie, hauteur, notes/rythme et caractéristiques spectrales
              ├── Chronologie des paroles → Repères temporels d'origine
              └── Séparation Kim/UVR facultative → Voix/accompagnement
                             └── Alignement multilingue des prononciations SOFA → Validation des repères caractère par caractère
                      ↓
       MusicReactiveHaptics : analyse des signaux, priorités entre couches, files d'attente, chronologie et reprise
                      ↓
       Apple Core Haptics : sortie des effets transitoires et continus, intensité et netteté
                      ↓
             Horloge multimédia réelle du lecteur, synchronisation uniforme pause/lecture/déplacement/interruption

Les trois modes d'expression indépendants de Music Haptic Engine :
- Retour haptique vocal : génère des impulsions haptiques transitoires à partir de la prononciation réelle des paroles et de repères d'alignement fiables. L'analyse audio locale complète la calibration des débuts de prononciation. Les repères futurs validés par le modèle sont prioritaires ; les caractères non confirmés ne sont pas directement considérés comme des preuves acoustiques. Une piste vocale isolée vérifiée permet de produire des impulsions sans alignement SOFA. Les repères fiables et complets par mot des paroles d’origine sont conservés sans relancer l’alignement. En l’absence de repères valides et de piste isolée, l’estimation du signal mélangé reste une solution de repli, distincte de la séparation vocale. Avec des paroles, limite les impulsions au nombre d’unités de prononciation de chaque ligne d’origine et localise les débuts par indices acoustiques vocaux. Les notes tenues, le vibrato et les variations de hauteur n’ajoutent pas d’impulsions. Sans paroles, suit les départs vocaux distincts. N’invente pas d’impulsion dans le silence et ne présente pas les estimations incertaines comme des repères validés par le modèle.
- Retour haptique de l'accompagnement : lorsqu'un signal audio est disponible, analyse les notes, les variations et les différents niveaux rythmiques pour produire des impulsions haptiques liées à l'accompagnement et aux notes. Les morceaux instrumentaux ne dépendent pas de paroles inventées.
- Retour haptique rythmique : effets continus et subtils qui s'adaptent à l'énergie, au rythme et aux variations du spectre musical. Les trois intensités faible, moyenne et forte correspondent respectivement à 0.40, 0.65 et 1.00 ; cette commande est indépendante des commandes voix et accompagnement et ne consiste pas en une simple répétition de vibrations à BPM fixe.

La sortie n'est ni une piste vibratoire contenue dans le fichier audio lui-même ni une conversion directe des animations de paroles en vibrations. Les capacités du moteur haptique du système, le routage, la session audio et les restrictions d'iOS au premier plan et en arrière-plan déterminent ensemble la sortie effective.

### 5.2 Intégration à votre propre lecteur : points d'entrée concrets du code source

Ce dépôt n'est pas un SDK autonome généraliste déjà empaqueté ; l'implémentation actuelle fonctionne en coordination avec la lecture sous iOS et les structures de données. Tous les chemins de lecture ci-dessous sont relatifs à Sources/HapticEngineCore.

| Module | Fichiers principaux | Rôle |
| --- | --- | --- |
| Cœur haptique | Core/Player/MusicReactiveHaptics.swift | Intensité haptique, modes, analyse de la hauteur et du rythme, chronologie/curseur, files d'attente, moteur Core Haptics et reprise après incident |
| Intégration de la lecture | Core/Player/PlayerServiceIOS.swift | Raccordement PCM, horloge multimédia en temps réel, repères des paroles, état réel de la lecture, réglages, routage et interruptions |
| Sortie audio | Implémentations du lecteur, dont Core/Player/Streaming/AudioPlaybackDeck.swift | Décodage/rendu audio, sortie sampleSink ; le lecteur reste responsable du son effectivement émis |
| Point d'entrée des modèles | Core/Player/MusicModelAssets.swift, MusicModelRuntime.swift | Liste des modèles connus, empreintes de fichiers, autotest d'inférence locale |
| Alignement des morceaux | Core/Player/MusicSongModelAligner.swift, MusicAlignmentInference.swift, MusicLyricAlignmentWindow.swift | Segmentation vocale, prononciations par langue, alignement temporel acoustique et validation des limites |
| Séparation des pistes | Core/Player/MusicSingingStems.swift | Voix/accompagnement, cache et empreintes de l'enregistrement et du modèle, reprise à partir d'un point de contrôle |
| Données d'alignement | Core/Player/MusicAlignmentSidecar.swift, MusicAlignmentJobs.swift, ModelAlignmentDiagnostics.swift | Enregistrement, tâches incrémentales, diagnostics |
| Aide à la prononciation | MusicMandarinPronunciation.swift, MusicJapanesePronunciation.swift, MusicKoreanPronunciation.swift, MusicEnglishPronunciation.swift, MusicPronunciationAdaptation.swift, MusicRomanVocalization.swift | Prononciation multilingue et normalisation des entrées |
| Configuration utilisateur | Core/Storage/SettingsManager.swift, Features/Pages/SettingsView.swift | Activation du retour haptique, modes, intensité rythmique et calibration des paroles |
| Visualisation | Features/Player/NowPlayingView.swift, AppleMusicLyricsColumn.swift, KaraokeLyricLine.swift | Affichage et surbrillance des paroles ; la visualisation ne doit pas devenir l'horloge haptique |

Étapes concrètes d'intégration :

1. Dans votre propre application iOS, utilisez Swift, AVFoundation et Core Haptics, et vérifiez les capacités matérielles au moyen de capabilitiesForHardware().supportsHaptics. Établissez d'abord une lecture audio locale ou une sortie de rendu stable.
2. Intégrez à votre target les fichiers principaux ainsi que les composants dont ils dépendent réellement : consommateurs PCM, structures de données, horloges, prononciation et cache. Ne copiez pas une seule classe avant de prétendre que les modèles et le retour haptique sont compilables indépendamment. Conservez les licences nécessaires.
3. Sur l'acteur principal (Main Actor), créez et conservez une instance de MusicReactiveHaptics. Ne recréez pas le moteur à chaque reconstruction du body SwiftUI. Lorsqu'un nouvel enregistrement est raccordé, appelez makeSampleSink(mediaClock:) ; la valeur de retour est @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void. Transmettez à ce sink les tampons PCM réellement rendus et les temps audio. La closure mediaClock doit renvoyer un MusicLyricHapticCursor.Media cohérent avec le temps multimédia réel, l'enregistrement et l'état de la lecture. Reportez-vous au raccordement engine.sampleSink dans PlayerServiceIOS.
4. Configurez setEnabled, setIntensity, setMode et setMusicBedStrength. Lorsque vous appelez setPlaying, fondez-vous sur l'état réel du lecteur (sortie en cours, absence de mise en mémoire tampon et de seek/déplacement), et pas uniquement sur l'aspect du bouton de lecture. Lors d'un changement de morceau ou du retrait de l'audio, utilisez detach() pour nettoyer l'ancien PCM, l'horloge des paroles et les retours haptiques.
5. Si vous disposez déjà des temps des paroles, transmettez l'ensemble des MusicLyricHapticMark de l'enregistrement correspondant et l'offset des paroles via setLyricMarks(_:offset:instrumental:). Les morceaux instrumentaux et les paroles inadaptées doivent être traités selon la stratégie instrumental.
6. Modèles vocaux et de paroles facultatifs : utilisez MusicModelAssets pour vérifier les fichiers, MusicModelRuntime pour vérifier l'inférence locale et MusicSongModelAligner pour aligner l'enregistrement sur la langue correspondante. Lorsque le modèle fournit des repères valides, mettez à jour les temps haptiques futurs au moyen de setModelLyricMarks(_:offset:after:) ; les impulsions haptiques passées ne doivent pas être rejouées. Pour calibrer les débuts de prononciation, utilisez setCalibratedLyricMarks(_:after:).
7. Raccordez les interruptions et reprises de la session audio, les changements de routage de sortie et le cycle de vie au premier plan et en arrière-plan. Inspirez-vous des appels setInterrupted, outputRouteDidChange, foregroundDidResume, recoverAfterOutputRouteIfPlaying et prepareForegroundManualResume de PlayerServiceIOS, entre autres. Le retour haptique ne doit reprendre qu'après la reprise effective de la lecture ; ne contournez pas la gestion du système en forçant le réveil du moteur haptique.
8. Les tests sur des appareils réels doivent au minimum couvrir : première lecture, musique instrumentale, absence de paroles, paroles alignées, changements rapides de morceaux, pause/reprise, seek, verrouillage de l'écran, connexion/déconnexion d'écouteurs, appel entrant, retour de l'arrière-plan au premier plan et mode économie d'énergie. Ne déclarez ni absence totale de caractères oubliés, ni latence nulle, ni absence totale d'images perdues avant vérification sur un appareil réel.

Il s'agit d'instructions d'intégration fondées sur les interfaces réelles de ce projet, et non d'un tutoriel SDK pouvant être copié-collé et utilisé sans ses dépendances. Adaptez vos types de lecteur et votre horloge multimédia selon les fichiers source réels. Le pont C vers les modèles ONNX et les fichiers de modèles sont des composants d'intégration supplémentaires facultatifs ; ils ne sont pas obligatoires pour le retour haptique PCM de base.

### 5.3 Qualité de l'alignement, langues mélangées et réutilisation

L'implémentation actuelle valide les résultats selon les empreintes de l'enregistrement et des paroles, et met en cache les données intermédiaires de séparation vocale. L'état des pistes de chant Kim et celui de l'alignement SOFA possèdent des indicateurs indépendants. L'alignement par modèle sélectionne les temps en fonction des prononciations connues, des preuves acoustiques et des limites fiables. Les langues mélangées sont adaptées au niveau de la prononciation, sans modifier arbitrairement les paroles affichées à l'origine. Pour les passages auxquels aucun chemin fiable n'a pu être associé, les repères temporels d'origine sont utilisés ou l'indétermination est signalée. Il ne faut pas inventer des résultats d'alignement pour embellir le taux d'achèvement. La sortie des pistes audio séparées doit être vérifiée à l'aide des empreintes de l'enregistrement et du modèle de séparation, afin d'éviter l'utilisation erronée d'une autre version d'un morceau portant le même nom.

Les deux indicateurs près du nom de l’artiste affichent séparément la progression de la séparation et de l’alignement des paroles. Le mode chant devient disponible lorsque les pistes Kim de voix et d’accompagnement correspondant à l’enregistrement sont validées et que le moteur de lecture locale est prêt. L’alignement des paroles n’est pas obligatoire.

## 6. Réglages, diagnostics et confidentialité

- Lecture locale et importation volontaire par l'utilisateur ; le nombre de morceaux n'est pas limité aux emplacements vides de l'accueil.
- Les réglages proposent le thème et la langue. Les modes clair et sombre peuvent suivre le système ou être choisis manuellement. L'interface comprend le chinois simplifié/traditionnel, l'anglais, le japonais, le coréen, le français, l'allemand, l'espagnol, le portugais et le russe.
- Les paroles en plein écran utilisent par défaut le mode A (en présence d'un texte original en langue étrangère) ; lorsqu'il n'existe qu'une piste chinoise, la piste disponible est utilisée. Vous pouvez choisir manuellement les options effectivement disponibles pour le morceau : 文 (chinois), A, bilingue, romanisation, etc. La sélection manuelle est conservée.
- Les journaux d'alignement des paroles enregistrent le modèle, l'étape, les motifs, les preuves, les réussites et les échecs, la source temporelle ainsi que les informations relatives aux lignes et aux caractères. Ils peuvent être exportés au format JSON structuré ; les champs historiques d'origine, les paroles d'origine et les données temporelles ne sont pas réécrits lors d'un changement de langue de l'interface.
- Le modèle vocal et l'alignement des paroles sont tous deux exécutés localement. Lors de l'association des paroles et des pochettes via le réseau, les informations de recherche nécessaires sont transmises aux services correspondants. Être hors ligne ou rencontrer une panne réseau ne signifie pas que la lecture locale cesse de fonctionner. N'envoyez pas de données non autorisées ni de journaux de diagnostic complets contenant des informations privées.
- La progression du stockage est répartie en six catégories : morceaux locaux, cache de traitement audio, cache d'images, autres caches, fichiers de modèles et données d'application. Les modèles et les pistes séparées sont souvent beaucoup plus volumineux que l'IPA. Supprimer le cache n'équivaut pas à supprimer l'audio d'origine ; évitez de supprimer par erreur les répertoires model ou 音乐.
- La fréquence de rafraîchissement n'est pas verrouillée de force à 60Hz ; les éléments visuels utilisent le rendu natif et l'interpolation temporelle de Core Animation, adaptés à l'écran et aux capacités du système. La réussite des tests géométriques et des scénarios dans le code ne prouve pas une fréquence réelle de 120Hz ni l'absence totale d'images perdues. L'état thermique du système, l'arrière-plan, la fréquence de rafraîchissement et le calcul des modèles peuvent tous affecter l'expérience réelle.

## 7. Compilation et développement

- Utilisez macOS et Xcode. La version actuelle est compilée en configuration Release dans l'environnement SDK iOS 27.3 de Xcode ; la compatibilité des appareils dépend de la cible de déploiement réelle, des API système et de la disponibilité des fonctionnalités.
- Ouvrez ios/MusicHapticEngine.xcworkspace et sélectionnez le schéma MusicHapticEngine.
- Le produit est HapticEngine.app et son Bundle ID est défini dans Config/AppIdentity.xcconfig. Vous pouvez choisir votre propre signature et appareil de développement ; ne copiez pas les identifiants de signature d'un tiers.
- Les réglages MHE_APP_NAME / MHE_BUNDLE_IDENTIFIER définissent le nom affiché et le Bundle ID. Le nom affiché est 触感引擎 ; le Bundle ID de développement peut utiliser .dev. Ne commitez pas de jetons personnels, d'identifiants privés ni d'informations sur vos appareils.
- Après compilation, signez et installez selon vos besoins. Un IPA non signé généré en Release n'accorde pas automatiquement un service de signature Apple ou le droit de publication sur l'App Store.
- Les modèles et les morceaux ne sont pas des ressources de compilation du Package ou de l'IPA ; ils doivent être importés par l'utilisateur conformément aux sections 3 et 4.
- Les tests de régression se trouvent dans Tests ; les résultats de compilation et de tests vérifiés sont consignés dans [CHANGELOG.md](CHANGELOG.md). Les performances sur appareil réel et les résultats des modèles nécessitent une validation distincte.

Ce projet propose trois pages principales, l’importation et la lecture locales, la recherche anonyme de paroles et de pochettes, le traitement des modèles, les paroles en plein écran et le fond fluide. Les poids des modèles sont importés séparément. Voir le [rapport de vérification du code source](SOURCE-REVIEW.md).

## 8. Technologies originales et déclaration relative au droit d'auteur

**© 2026 粗糙的鹿包 / Clumsy Fawn**. Le code de programme original nouvellement ajouté au projet et dont l'originalité est établie, les créations graphiques et expressions originales des animations d'interaction, ainsi que la documentation technique originale bénéficient des droits d'auteur correspondants conformément à la loi. Les crédits du projet mentionnent également la collaboration de ChatGPT par IA au développement et à la documentation ; cela ne prétend ni conférer à ChatGPT des droits exclusifs sur des éléments tiers ou sur le projet, ni indiquer que celui-ci bénéficie du soutien officiel d'OpenAI. Les contributions originales au développement sont présentées ci-dessous selon leur importance pour le cœur du projet (uniquement pour les implémentations nouvellement ajoutées à ce projet, sans revendiquer de droits exclusifs sur les algorithmes généraux, les modèles, les frameworks système Apple ou les implémentations tierces existantes) :

1. Signal haptique musical et mise en correspondance rythmique : implémentation de l'analyse audio PCM et des correspondances avec l'intensité et la netteté haptiques, le rythme des notes, les pics et creux d'énergie ; commande indépendante et combinaison multicouche des impulsions vocales, du retour haptique de l'accompagnement et du rythme continu.
2. Synchronisation temporelle de la prononciation et des retours haptiques : repères haptiques pour chaque unité de prononciation, calibration des débuts de prononciation des paroles, mise à jour de la chronologie, planification des effets transitoires à exécuter, unification du temps de lecture et de l'horloge haptique, et stratégies haptiques pour les morceaux sans paroles ou instrumentaux.
3. Fonctionnement et reprise du moteur haptique : activation conditionnée à l'état de la sortie audio, pause/reprise, seek, interruptions audio, changements de routage de sortie, reprise entre premier plan et arrière-plan, gestion du cycle de vie des files d'attente haptiques et des repères confirmés.
4. Intégration des modèles locaux et extensions de l'alignement : version/empreinte des modèles de séparation, intégration des configurations SOFA pour quatre langues, adaptation des entrées de prononciation multilingues, validation des limites entre les lignes, diagnostic précis des résultats acoustiques non confirmés, enregistrement des repères temporels valides et traitement incrémental.
5. Mise en cache et réutilisation des pistes voix/accompagnement : empreintes SHA-256 de l'enregistrement et du modèle de séparation, vérification des pistes séparées, indépendance des états d'alignement et de séparation, gestion des fichiers et stratégie de points de contrôle.
6. Nouvelles interfaces, icônes et interactions de l'application indépendante : cartes de la bibliothèque locale, palette thématique, effets indépendants et multicouches sur les icônes existantes, coordination native des anneaux et des textes pour les trois intensités rythmiques, visualisation des catégories de stockage, interface multilingue, ainsi que conditions d'utilisation de l'application et affichage des diagnostics.
7. Présentation originale du projet, scénarios de régression, documentation de développement et code source nouvellement ajouté ; l'attribution est étayée par le contenu réel des fichiers, l'historique des versions et les relevés des modifications.

Ce qui précède ne constitue ni une revendication de brevet, ni un certificat d'enregistrement du droit d'auteur d'un logiciel, ni un transfert de droits sur du code open source existant. HapticEngine est un produit disposant d'une identité d'exécution indépendante ; le dépôt actuel contient encore du code source dérivé ou réutilisé de lecteurs open source existants. Les droits d'auteur, licences et mentions obligatoires de leurs auteurs et contributeurs d'origine sont conservés ; le code tiers n'est pas présenté comme une création propre au projet.

### Licences open source et tierces

Les fichiers de licence généraux du code source actuel, notamment LICENSE (GNU AGPL-3.0-or-later), COPYING et ThirdPartyNotices/, constituent le fondement de la licence. La distribution du code source, des versions modifiées et des exécutables doit respecter les conditions de licence effectivement applicables. Les autorisations d'origine, mentions de droit d'auteur, indications de modifications et licences nécessaires ne doivent pas être supprimées. Le socle de lecteurs préexistant fait intervenir notamment Coda (Wow-CaiCai et contributeurs) et Kumone (missuo et contributeurs) ; consultez le répertoire des licences tierces. Cette mention ne signifie pas que leurs auteurs ont participé aux nouveaux développements haptiques du projet ou qu'ils le cautionnent.

Apple Core Haptics, AVFoundation, SwiftUI, UIKit et Metal sont des technologies de la plateforme Apple. ONNX Runtime est un framework d’inférence externe ; le projet utilise le XCFramework 1.22.0. Ce paquet de revue des sources ajoute la [LICENSE](ThirdPartyNotices/ONNXRuntime-1.22.0-LICENSE.txt) et les [ThirdPartyNotices](ThirdPartyNotices/ONNXRuntime-1.22.0-ThirdPartyNotices.txt) du tag officiel v1.22.0 de Microsoft. Avant publication, il reste nécessaire de vérifier la provenance du binaire exact et les droits de toutes les dépendances ; la simple mention « open source » ne suffit pas. Voir https://github.com/microsoft/onnxruntime .

Kim Vocal 2, UVR 9482, les poids SOFA, les dictionnaires de prononciation et les autres modèles tiers ne sont pas des modèles originaux du projet ; la conversion ou l'intégration ne transfère pas automatiquement les droits d'auteur du modèle d'origine. Les licences et conditions de redistribution de chaque modèle ou dictionnaire doivent être vérifiées séparément. Les droits sur la musique, les paroles, les pochettes et les noms de plateformes externes appartiennent à leurs titulaires respectifs ; le projet ne sous-licencie pas leur utilisation.

Les LICENSE, COPYING et ThirdPartyNotices existants sont conservés. La licence et les avis du tag officiel d’ONNX Runtime ont été ajoutés ; la provenance et la portée des droits du binaire exact restent à examiner. Les licences de redistribution des poids de tous les modèles cités n’ont pas encore été vérifiées individuellement ; aucun poids n’est distribué dans l’archive des sources ni dans l’IPA. Consultez la [revue des licences des poids des modèles](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md) pour les éléments publics et les points non résolus. Ne commettez pas de musique commerciale, de comptes de plateformes, de clés ou de données de diagnostic privées dans un dépôt GitHub public.

## 9. Retours et identification des problèmes

Lorsque vous signalez un problème, indiquez de préférence la version de l'application et le Build, la version du système de l'appareil, si le retour haptique est activé, le format musical réel (n'incluez pas d'enregistrement que vous n'avez pas le droit de distribuer), le résultat de vérification des fichiers de modèles, les motifs correspondants dans les journaux d'alignement, les étapes de reproduction et un enregistrement vidéo de l'écran. Pour les problèmes d'animation, précisez la page, l'action (appui/défilement/retour/restauration après le centre de notifications), le thème, la langue, et si de la musique est en cours de lecture ou un modèle s'exécute en arrière-plan. Cela facilite l'identification du problème dans le code et dans l'état réel de la lecture, en évitant d'écrire des règles excessivement adaptées à un morceau particulier.

---

Site du développeur : https://github.com/svip1321

## 10. Projets en amont, origines techniques et licences

Ces projets fournissent des bases ou des références pour la lecture, l'interface, les paroles et le traitement par modèles. Les mentions d'origine et licences applicables sont conservées. Les nouvelles fonctions haptiques, l'intégration des modèles et les animations sont distinguées des parties héritées et adaptées. La licence du code ne constitue pas une autorisation de redistribuer les poids.

**Périmètre des contributions à l’interface :** Les nouveaux écrans Accueil, Réglages et Accord, le thème et les animations coordonnées sont des ajouts de ce projet. Les paroles en plein écran et le détail du lecteur conservent des adaptations du rendu, de la structure de lecture et des transitions d’amont. Les commandes conservées, dont le minilecteur, ont aussi des implémentations ou références d’amont : leur provenance et leur licence réelles sont indiquées sans attribuer les nouveaux écrans aux projets antérieurs.

| Projet | Usage / relation | Licence ou état de vérification |
| --- | --- | --- |
| [Coda](https://github.com/Wow-CaiCai/Coda) | Code de lecture hérité et commandes conservées (dérivés) | AGPL-3.0-or-later |
| [Kumone](https://github.com/missuo/kumone) | Projet en amont de la base dérivée | LGPL-3.0 |
| [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) | Lecture iOS (intégrée) | MIT |
| [MeloX](https://github.com/youshen2/MeloX) | Rendu et transitions des paroles en plein écran/détails du lecteur (adaptés) ; références des commandes conservées | GPL-3.0-only |
| [BetterLyrics](https://github.com/jayfunc/BetterLyrics) | Arrière-plans fluides (référence) | Voir les mentions d'origine |
| [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper) | Recherche et décodage des paroles (intégration/référence) | Apache-2.0 |
| [Beans-Music](https://github.com/XIaodou0416/Beans-Music) | Protocoles anonymes de paroles et pochettes (adaptés) | MIT |
| [Lucide](https://github.com/lucide-icons/lucide) | Icônes (référence/adaptation) | ISC |
| [Kim Vocal 2](https://github.com/KimberleyJensen/kmdx-net_music-source-separation) | Séparation voix/accompagnement | Redistribution des poids exacts non vérifiée |
| [Ultimate Vocal Remover (UVR)](https://github.com/Anjok07/ultimatevocalremovergui) | Référence de modèles de séparation | MIT (GUI); Redistribution des poids exacts non vérifiée |
| [SOFA](https://github.com/qiuqiao/SOFA) | Alignement phonétique | Redistribution des poids exacts non vérifiée |
| [ONNX Runtime 1.22.0](https://github.com/microsoft/onnxruntime) | Inférence locale | MIT |
| [Apple Core Haptics](https://developer.apple.com/documentation/corehaptics) | Framework haptique du système | Apple SDK |

L'[index des tiers](ThirdPartyNotices/README.md) conserve les origines historiques et les mentions complètes ; la [vérification des licences des poids](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md) détaille les quatre langues. Ces mentions historiques ne décrivent pas les fonctions actuelles de l'application.

### À toutes les personnes qui contribuent à l'open source

Chaque ligne de code partagée avec générosité peut devenir le point de départ du rêve de quelqu'un d'autre. Music Haptic Engine n'en serait pas là sans ces personnes que nous n'avons peut-être jamais rencontrées, mais qui choisissent de partager leur savoir et leur passion avec le monde.

Merci à chaque projet en amont, à chaque mainteneur et à chaque personne qui y contribue. Grâce aux bases que vous avez bâties, nous avons pu transformer notre amour de la musique en une chaleur que l'on peut ressentir du bout des doigts.

Puisse cet esprit de l'open source continuer à se transmettre, pour que la musique soit non seulement entendue, mais aussi ressentie.
