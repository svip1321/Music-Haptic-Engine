# Music Haptic Engine

[🇨🇳 简体中文](README.zh.md) · [🇬🇧 English](README.en.md) · [🇯🇵 日本語](README.ja.md) · [🇰🇷 한국어](README.ko.md) · [🇪🇸 Español](README.es.md) · [🇫🇷 Français](README.fr.md)

> Que la música no solo se oiga, sino que también se sienta.
>
> Versión: 1.0.42 (Build 42) | Créditos de publicación: 粗糙的鹿包 (Clumsy Fawn) y ChatGPT (colaboración de IA en el desarrollo y la documentación)

> En el arranque en frío, se indexan las canciones locales y se decodifican las portadas guardadas de la primera pantalla antes de mostrar las tarjetas; solo las canciones sin portada usan un marcador de color. Si la siguiente línea lo confirma, se corrige una duración de línea insuficiente sin cambiar las marcas temporales originales de las palabras. En las letras a pantalla completa queda únicamente el bloqueo fijo a la derecha; se elimina el botón Más y su menú. Se conservan la coincidencia automática, la recuperación de red y la coincidencia manual.

> La coincidencia automática continúa pista por pista sin esperar las transiciones visuales. Solo la portada activa muestra un anillo nativo del color del tema que comparte su transformación con aparición y desaparición suaves. Sin actualizaciones de SwiftUI por fotograma ni frecuencia fija; se conservan los toques y las pulsaciones largas.

> La coincidencia automática prioriza QQ Music; si no coincide, prefiere las marcas temporales originales de palabras o grupos de otras fuentes y después la letra por líneas de NetEase. Las portadas se verifican de forma independiente en QQ, NetEase y alternativas fiables; la coincidencia manual no cambia. Los cierres japoneses de duración cero y los grupos con tiempos válidos no se clasifican erróneamente y las vibraciones siguen los ataques vocales observados.
>
> Music Haptic Engine (nombre visible en iOS: 触感引擎) es una demostración técnica de la implementación de la háptica musical, la experiencia táctil y sus controles interactivos. La interfaz gráfica usa audio local como medio para experimentar y verificar la háptica. No incluye canciones comerciales, letras, carátulas ni pesos de modelos. El código fuente está destinado a revisión y desarrollo.


En **Ajustes → Pantalla e idioma → Color del tema**, elige Morado ahumado (predeterminado `#907DB6`), Rojo (`#EC4949`), Verde jade, Azul bruma o Rosa empolvado. Cada nombre tiene una muestra de color delante y la opción seleccionada muestra una marca a la derecha. La elección se guarda independientemente del modo claro/oscuro y actualiza los controles del tema y las bandas de almacenamiento sin reiniciar la reproducción. Los fondos fluidos de las carátulas y los colores de estado siguen siendo independientes.


El icono de inicio sigue el tema mediante iconos alternativos de Icon Composer, conservando los trazos blancos y las capas de vidrio; iOS controla la apariencia transparente o tintada. Se preparan las portadas de las pistas siguientes y anteriores y se publica una portada o un marcador neutro junto con los metadatos de la pantalla bloqueada.

## Capturas de la aplicación

| Inicio: audio local y controles interactivos hápticos | Ajustes: pantalla e idioma, respuesta háptica (interfaz en japonés) |
| --- | --- |
| <a href="docs/screenshots/home.png"><img src="docs/screenshots/home.png" width="300" alt="Inicio"></a> | <a href="docs/screenshots/settings.png"><img src="docs/screenshots/settings.png" width="300" alt="Ajustes"></a> |

Archivos HEIC originales proporcionados por el publicador: [IMG_8431.HEIC](docs/screenshots/original/IMG_8431.HEIC) · [IMG_8432.HEIC](docs/screenshots/original/IMG_8432.HEIC)

Las capturas muestran la interfaz. Las portadas y los títulos visibles pertenecen a sus respectivos titulares; no se incluyen por separado portadas ni música comercial. Verifica los derechos de exhibición antes de redistribuir públicamente las capturas.

## 1. Qué problema pretende resolver el proyecto

El núcleo de Music Haptic Engine no es la agregación de plataformas musicales, sino **transformar la música que se está reproduciendo en retroalimentación háptica que refleja la altura tonal, la intensidad, el ritmo, la posición de la pronunciación y las distintas capas de voz y acompañamiento**.

- Sin modelos, emplea la señal PCM del audio reproducido localmente y las marcas temporales existentes de la letra para generar respuesta háptica.
- Con el modelo correcto de separación de voz, puede extraer la voz de la grabación, analizar por separado la voz y el acompañamiento, y generar pistas para el modo de canto.
- Con los modelos de alineación SOFA, puede alinear una letra conocida con la pronunciación real y calibrar la respuesta háptica de cada carácter o unidad de pronunciación, sin marcar por la fuerza como alineados los caracteres que carecen de evidencia acústica.
- Apple Core Haptics programa la salida háptica según el tiempo real del reproductor, en lugar de generar vibraciones en función del desplazamiento de la letra o de las animaciones visuales.

El proyecto está orientado a los archivos musicales y modelos locales. La reproducción básica no requiere instalar los modelos de los cuatro idiomas. La búsqueda pública de letras y carátulas es una función auxiliar opcional.

## 2. Inicio rápido

1. Instala un IPA adecuado para tu dispositivo y correctamente firmado; abre la aplicación por primera vez y lee las condiciones de uso.
2. Abre la app nativa Archivos del iPhone → Explorar → **En mi iPhone → 触感引擎**.
3. Coloca la música local obtenida legalmente en la carpeta «音乐». También puedes volver a la aplicación y mantener pulsado un espacio reservado en la página principal para importar música.
4. Vuelve a la aplicación. Se explorará el directorio de música y se mostrarán las canciones disponibles; la biblioteca vacía muestra ocho espacios reservados por defecto, pero después de importar archivos no existe un límite de ocho canciones.
5. Pulsa una canción para reproducirla. En Ajustes → Retroalimentación háptica, activa la háptica musical y comprueba los tres controles de voz, acompañamiento y ritmo que necesites. La intensidad del ritmo se puede ajustar a baja, media o alta.
6. Si necesitas separar la voz en pistas o calibrar cada carácter de la letra, instala primero el modelo correspondiente en la carpeta «model»; después, comprueba los archivos y ejecuta las autopruebas en Ajustes → Gestión de modelos.
7. Mantén pulsada una canción en la página principal para asociar manualmente su letra o portada, generar voz y acompañamiento con Kim o ejecutar la alineación mediante modelos. Si la canción ya tiene letra o portada, también puedes volver a asociarlas manualmente.

Ten en cuenta que debes disponer del derecho de uso de los archivos originales de música y letra. El proyecto no distribuye canciones comerciales para pruebas y tampoco recomienda publicar junto con el código fuente las canciones compradas para uso personal.

**Descarga del archivo de modelos:** Esta versión reutiliza el paquete de modelos original. Si ya lo tienes, no necesitas descargarlo de nuevo. Abre [v1.0.21 Release (archivo de modelos)](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.21), selecciona `HapticEngine-Models.zip` en Assets, comprueba el SHA-256 de la sección 2.1, descomprímelo e impórtalo según la sección 4. El uso y la redistribución de cada peso están sujetos a su licencia.

### 2.1 Verificación de integridad de las descargas (SHA-256)

Se recalcularon en el equipo de desarrollo los SHA-256 de los dos archivos originales de descarga de la tabla y coinciden con las huellas proporcionadas por el publicador. Completa la descarga, ejecuta los siguientes comandos en el directorio que contiene los archivos y compara carácter por carácter las 64 cifras hexadecimales con la tabla (las mayúsculas y minúsculas son equivalentes). Si no coinciden, no instales, extraigas ni importes el archivo; vuelve a obtenerlo a través de un canal de confianza del publicador. SHA-256 verifica que los bytes coinciden con una referencia fiable, pero no sustituye la firma de código, la autenticación de autor ni una autorización de redistribución de modelos. Volver a firmar o comprimir modifica el hash. El archivo de modelos no se incluye en las fuentes; el publicador es responsable de proporcionar los archivos de lanzamiento. Tras extraerlo, verifica también las huellas de cada modelo de la sección 4.

| Archivo | Bytes exactos | SHA-256 |
| --- | ---: | --- |
| Music-Haptic-Engine-Demo-1.0.42.ipa | 36,277,399 | 0e6d9d951144fd68d1cfe10cc2782f5bf7d66e910e7dec407a4467a429b41f5d |
| 触感引擎Models.zip / HapticEngine-Models.zip | 1,598,407,264 | aa3b146f665886ac02317f9c013d6a86d2fbb03bb0f72e06e7dcff053beef7d5 |

Los dos nombres del archivo de modelos representan exactamente el mismo contenido. Si descargas HapticEngine-Models.zip con el nombre ASCII, sustituye el nombre chino original por este en los comandos de abajo. Ambos comparten el SHA-256. Esta comprobación verifica únicamente el contenido de los archivos; la disponibilidad de los archivos de lanzamiento depende de los elementos que figuren realmente en la página Releases.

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

## 3. Archivos, rutas de ejecución y normas de importación

### 3.1 Único directorio correcto visible para el usuario

En el gestor de archivos de iOS:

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

El nombre «音乐» está en chino y «model», en inglés y en minúsculas. Coloca los modelos directamente en model, sin añadir una carpeta adicional que corresponda al directorio externo del archivo comprimido descargado. No es necesario instalar los modelos de los idiomas que no vayas a utilizar. Descomprime los archivos localmente en la app Archivos y espera a que termine la copia antes de realizar las autopruebas; que un archivo figure en iCloud Drive sin estar descargado no significa que ya esté en los documentos de la aplicación.

### 3.2 Directorios internos de la sandbox de iOS

El Bundle ID independiente de la aplicación es com.lubao.musichapticspreview. Tras la instalación, el sistema le asigna un UUID de contenedor. No se utiliza ninguna ruta absoluta fija, por lo que no debes codificar de forma rígida un UUID bajo /var/mobile/....

| Finalidad | Ruta relativa |
| --- | --- |
| Música del usuario | Documents/音乐 |
| Modelos del usuario | Documents/model |
| Estado del reproductor y datos persistentes de la aplicación | Library/Application Support/com.lubao.musichapticspreview/ |
| Caché general que se puede regenerar | Library/Caches/com.lubao.musichapticspreview/ |
| Resultados de alineación | Documents/lyric/aligned/ |
| Caché de pistas separadas | Library/Caches/MusicSingingStems/ |
| Datos temporales de procesamiento no persistentes | temporaryDirectory proporcionado por el sistema |

La implementación de las rutas de archivos se encuentra en Core/Storage/HapticEnginePaths.swift, HapticEngineDirectories.swift, HapticEngineUserFolders.swift y Core/HapticEngineIdentity.swift. La versión 1.0.21 eliminó la lectura alternativa del antiguo directorio de estado del reproductor y los directorios temporales con el nombre antiguo. La aplicación solo carga modelos desde su propio directorio model y no admite los directorios de modelos de otras aplicaciones. Los símbolos internos heredados del proyecto anterior no representan las rutas reales de ejecución.

El uso compartido de archivos de iOS se habilita mediante UIFileSharingEnabled y LSSupportsOpeningDocumentsInPlace en Info.plist. Si todavía no aparece el directorio, abre la aplicación por primera vez y vuelve a Archivos; comprueba que estás en «En mi iPhone» y no en iCloud Drive.

### 3.3 Música, letras y portadas

Se admiten los formatos locales habituales que pueda decodificar el sistema, como MP3, FLAC, WAV, AAC/M4A, ALAC, AIFF y CAF. La disponibilidad de determinados contenedores OGG, Opus, WMA o APE depende de las capacidades reales de decodificación del sistema; no se garantiza la reproducción de un archivo solo por su extensión. Al importar, asegúrate de que el audio de origen sea legal y esté completo; no trates como audio convencional una descarga incompleta o un contenedor cifrado.

El audio puede contener etiquetas nativas y portadas o letras incrustadas. Es posible colocar junto al archivo de audio un LRC y una imagen con el mismo nombre base. Las letras locales existentes y las asociaciones manuales tienen prioridad; la asociación automática en línea completa el contenido que falta, y puedes mantener pulsada una canción para volver a asociarla. La asociación automática se verifica según el título, el intérprete, la versión, la duración y otros datos. Si falla una interfaz de red, se conservan los datos locales y no se descarga música automáticamente.

La información temporal existente en el LRC puede servir como límite inicial para la alineación. Una vez validada, la salida del modelo permite una temporización y una respuesta háptica más detalladas, carácter por carácter. No se deben mezclar letras y pistas vocales correspondientes a grabaciones distintas simplemente cambiando sus nombres de archivo.

## 4. Instalación y verificación de modelos

Los modelos no están incluidos en el IPA. El programa reconoce un conjunto limitado de versiones de modelos conocidos y verifica su tamaño y SHA-256; no es posible ejecutar cualquier archivo ONNX/CKPT cambiándole el nombre. La aplicación puede enumerar otros archivos de modelos reconocidos, pero eso no significa que admita su inferencia. Debes obtener modelos que coincidan con las tablas siguientes y las licencias correspondientes; si el proveedor ofrece una versión diferente, no simules su compatibilidad cambiando el nombre del archivo.

### 4.1 Modelos de separación de voz

| Modelo | Nombre de archivo | Tamaño exacto en bytes | SHA-256 |
| --- | --- | ---: | --- |
| Kim Vocal 2 (predeterminado, especificado para generar las pistas de canto) | Kim_Vocal_2.onnx | 66,759,214 | ce74ef3b6a6024ce44211a07be9cf8bc6d87728cc852a68ab34eb8e58cde9c8b |
| UVR 9482 (separación opcional para la alineación) | UVR_MDXNET_9482.onnx | 29,704,436 | f4f365207c56deb115bceedff3ad8fe98a751c745f9e370cecec6226b8b47184 |

Kim puede generar pistas verificadas de voz y acompañamiento; 9482 es otra opción independiente de separación de voz. El modelo de separación utilizado para alinear la letra se puede seleccionar por separado, y cambiarlo no sustituye las pistas de canto existentes creadas con Kim. Los pesos deben proceder de una fuente legítima, y el inventario de archivos y su verificación se definen en MusicModelAssets.swift. Consulta el proyecto UVR: https://github.com/Anjok07/ultimatevocalremovergui .

### 4.2 Modelos SOFA de alineación por unidad de pronunciación

Cada idioma requiere un ONNX y su correspondiente configuración JSON. El inglés necesita además un diccionario de pronunciación independiente. El programa verifica el SHA-256 de los pesos, el SHA-256 de la configuración, los campos de configuración y el vocabulario. Su finalidad es alinear la pronunciación correspondiente a una letra conocida; no es un ASR de propósito general que transcriba o traduzca música arbitraria.

| Idioma | Archivo de pesos | Archivo de configuración | Tamaño exacto de los pesos en bytes |
| --- | --- | --- | ---: |
| Chino zh | SOFA-zh.onnx | SOFA-zh-config.json | 406,668,551 |
| Japonés ja | SOFA-ja.onnx | SOFA-ja-config.json | 406,664,911 |
| Coreano ko | SOFA-ko.onnx | SOFA-ko-config.json | 406,665,951 |
| Inglés en | SOFA-en.onnx | SOFA-en-config.json | 406,660,751 |

| Idioma | SHA-256 de los pesos | SHA-256 de la configuración |
| --- | --- | --- |
| zh | 5991ed32ab0e04078afe387fa44fe98f0b5c0aef7c0004da5f8afa86040e9bb4 | ac298de968d2ed72f3939077caa83d512ae2a2cb57620dc01e22a9a944003473 |
| ja | 9a8539e9544b490285ffdccf8f4ebd24b6ad7923f104d49bfca07b6f901acad6 | 8b86841adf2abbd90fd80f875485b46a80453a2ffacb7797399e4b716e3a68eb |
| ko | 25560f98ffdc9bfb1d7127e8342482b9500c7d059ae83b00faa5fdb7fa8d364f | bcd30a3d38d6e10a207d50d90a0363892600429eca8c0f4a1a14755927443ec5 |
| en | df6f21baf49e6486b42526aed344672f4a3731092534f1050a4dccc557b8ae01 | de1ae854ce2425fce52c41b3386d0a1b0497742a2d4e8b6b2a94521512f38d95 |

Diccionario de inglés SOFA-en-dictionary.txt: 3,377,531 bytes, SHA-256: 1b2a52ac559169196cb7cdfd3edcfe3947d37ec6a28a6ec281abac838331439c. Los archivos de configuración deben ser los productos de la conversión correspondiente; no se pueden sustituir por cualquier JSON con el mismo nombre. Los parámetros se describen mediante campos como schemaVersion, language, sampleRate, hopLength, scaleFactor, vocabularySize y phonemes.

Consulta el proyecto original SOFA: https://github.com/qiuqiao/SOFA . La procedencia de los pesos y la licencia correspondiente dependen del proveedor de cada versión. El formato original de los modelos upstream no necesariamente cumple directamente el contrato de modelos ONNX y vocabulario de este proyecto. La decisión efectiva del programa se basa en MusicModelRuntime.swift y MusicEnglishPronunciation.swift.

### 4.3 Autopruebas, espacio y errores habituales

Abre Ajustes → Gestión de modelos → Comprobar archivos locales y ejecuta por separado las autopruebas de inferencia en el dispositivo. Las autopruebas emplean entradas numéricas sintéticas y no reproducen canciones; verifican que se pueda cargar un modelo determinado y obtener una salida básica de inferencia, pero no demuestran que cualquier pieza musical real pueda alinearse con precisión.

- Modelo no encontrado: comprueba la jerarquía de directorios, el nombre exacto del archivo y que el archivo se haya descargado localmente.
- Falta la configuración o el diccionario: comprueba que estén presentes todos los archivos obligatorios del idioma correspondiente.
- El tamaño o el hash del archivo no coincide: vuelve a comprobar la versión, sin eludir la verificación.
- Falla la autoprueba del modelo: revisa los diagnósticos y comprueba la versión correcta de la conversión ONNX, la compatibilidad del entorno de ejecución y la integridad de los archivos.
- La separación y la alineación dependen en gran medida de la memoria, el almacenamiento disponible y el rendimiento del dispositivo. Los pesos de los cuatro idiomas ocupan aproximadamente 1.63 GB, además de los modelos de separación, las configuraciones, los diccionarios y la caché de pistas. Se recomienda reservar espacio adicional suficiente.
- Interrupción de la alineación: se puede pausar y continuar, retomando desde un punto de control válido al volver al primer plano; se evita volver a procesar los resultados temporales ya confirmados. Cerrar la aplicación puede detener tareas en ejecución. Cuando vuelvas a abrirla, comprueba las tareas y los registros; no se debe prometer que iOS ejecute incondicionalmente inferencias intensivas en segundo plano.

## 5. Principios de la respuesta háptica e integración del código fuente

### 5.1 Flujo de datos

    Audio local obtenido legalmente → Decodificación/salida PCM del reproductor
              ├── Audio → Energía, altura tonal, notas/ritmo y características espectrales
              ├── Cronología de la letra → Marcas temporales originales
              └── Separación opcional Kim/UVR → Voz/acompañamiento
                             └── Alineación de pronunciación multilingüe SOFA → Marcas verificadas por carácter
                      ↓
       MusicReactiveHaptics: análisis de señal, prioridades de capas, cola, cronología y recuperación
                      ↓
       Apple Core Haptics: salida de patrones transitorios y continuos, intensidad y nitidez
                      ↓
             Reloj multimedia real del reproductor, sincronización de pausa/reproducción/búsqueda/interrupción

Las tres expresiones independientes de Music Haptic Engine:
- Respuesta háptica de voz: genera pulsos hápticos transitorios a partir de la pronunciación real de la letra y las marcas de alineación fiables, complementando la calibración de los inicios de sonido mediante el análisis local del audio. Las marcas futuras confirmadas por el modelo tienen prioridad; los caracteres no confirmados no se consideran directamente evidencia acústica. Una pista vocal aislada y verificada puede generar pulsos sin alinear con SOFA. Se conservan las marcas de tiempo fiables y completas por palabra sin repetir la alineación. Si no existen tiempos válidos ni una pista aislada, la estimación de la mezcla es una alternativa, no equivalente a la separación vocal. Con letra, limita los pulsos al número de unidades de pronunciación de cada línea original y localiza los inicios mediante evidencia acústica vocal. Las notas sostenidas, el vibrato y los cambios de tono no añaden pulsos. Sin letra, sigue los inicios vocales independientes. No inventa pulsos en silencio ni afirma que las estimaciones inciertas sean tiempos verificados por el modelo.
- Respuesta háptica de acompañamiento: cuando hay señal de audio, analiza las notas, variaciones y capas rítmicas para generar pulsos hápticos relacionados con el acompañamiento y las notas; la música instrumental no depende de letras inventadas.
- Respuesta háptica de ritmo: respuesta continua y sutil, ajustada a los cambios de energía, ritmo y espectro de la música. Los tres niveles bajo/medio/alto equivalen a 0.40, 0.65 y 1.00, respectivamente; se controlan independientemente de la voz y el acompañamiento y no se limitan a vibraciones repetidas con un BPM fijo.

La salida no es una pista de vibración propia del archivo de audio ni una conversión directa de las animaciones de letras en vibraciones. Las capacidades del actuador del sistema, la ruta de salida, la sesión de audio y las restricciones de iOS en primer y segundo plano determinan en conjunto la salida real.

### 5.2 Cómo conectarlo a tu propio reproductor: puntos concretos de entrada en el código fuente

Este repositorio no es un SDK universal independiente ya empaquetado; la implementación actual funciona conjuntamente con la reproducción y las estructuras de datos de iOS. Las ubicaciones de referencia son relativas a Sources/HapticEngineCore.

| Módulo | Archivos principales | Finalidad |
| --- | --- | --- |
| Núcleo háptico | Core/Player/MusicReactiveHaptics.swift | Intensidad háptica, modos, análisis de altura tonal y ritmo, cronología/cursor, colas, motor Core Haptics y recuperación de errores |
| Integración con reproducción | Core/Player/PlayerServiceIOS.swift | Conexión PCM, reloj multimedia en tiempo real, marcas de letras, estado real de reproducción, ajustes, rutas/interrupciones |
| Salida de audio | Core/Player/Streaming/AudioPlaybackDeck.swift y otras implementaciones del reproductor | Decodificación/renderizado de audio, salida sampleSink; el reproductor sigue siendo responsable del sonido real |
| Entrada de modelos | Core/Player/MusicModelAssets.swift, MusicModelRuntime.swift | Inventario de modelos conocidos, hashes de archivos y autopruebas de inferencia local |
| Alineación de canciones | Core/Player/MusicSongModelAligner.swift, MusicAlignmentInference.swift, MusicLyricAlignmentWindow.swift | Segmentación de voz, pronunciación por idioma, alineación temporal acústica y validación de límites |
| Separación de pistas | Core/Player/MusicSingingStems.swift | Voz/acompañamiento, caché y huellas de grabación/modelo, continuación del cálculo desde un punto de control |
| Datos de alineación | Core/Player/MusicAlignmentSidecar.swift, MusicAlignmentJobs.swift, ModelAlignmentDiagnostics.swift | Persistencia, tareas incrementales y diagnóstico |
| Asistencia de pronunciación | MusicMandarinPronunciation.swift, MusicJapanesePronunciation.swift, MusicKoreanPronunciation.swift, MusicEnglishPronunciation.swift, MusicPronunciationAdaptation.swift, MusicRomanVocalization.swift | Pronunciación multilingüe y normalización de entradas |
| Configuración de usuario | Core/Storage/SettingsManager.swift, Features/Pages/SettingsView.swift | Activación de háptica, modos, intensidad rítmica y calibración de letras |
| Visualización | Features/Player/NowPlayingView.swift, AppleMusicLyricsColumn.swift, KaraokeLyricLine.swift | Presentación y resaltado de letras; la visualización no debe convertirse en el reloj háptico |

Pasos concretos de integración:

1. Utiliza Swift, AVFoundation y Core Haptics en tu propia aplicación iOS y comprueba capabilitiesForHardware().supportsHaptics. Primero establece una salida estable de reproducción o renderizado de audio local.
2. Incorpora a tu target los archivos centrales junto con los consumidores PCM, las estructuras de datos y los componentes de reloj, pronunciación y caché de los que realmente dependen. No copies solo una clase para después afirmar que los modelos y la háptica pueden compilarse de manera independiente. Conserva las licencias necesarias.
3. Crea y conserva una instancia de MusicReactiveHaptics en el actor principal. No reconstruyas el motor cada vez que se recrea SwiftUI body. Al conectar una nueva grabación, llama a makeSampleSink(mediaClock:), cuyo valor de retorno es @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void. Envía a ese sink los búferes PCM realmente renderizados y el tiempo del audio. El cierre mediaClock debe devolver MusicLyricHapticCursor.Media en consonancia con el tiempo multimedia real, la grabación y el estado de reproducción; consulta la conexión de engine.sampleSink en PlayerServiceIOS.
4. Configura setEnabled, setIntensity, setMode y setMusicBedStrength. Al llamar a setPlaying, basate en el estado real del reproductor (produciendo salida, sin almacenamiento en búfer y sin seek/desplazamientos del control de posición), no únicamente en la apariencia del botón de reproducción. Al cambiar de canción o descargar el audio de la memoria, utiliza detach() para eliminar el PCM anterior, el reloj de letras y la háptica anterior.
5. Si ya dispones de tiempos de letras, envía la colección MusicLyricHapticMark correspondiente a la grabación y el offset de la letra mediante setLyricMarks(_:offset:instrumental:). La música instrumental o las letras no aplicables deben seguir la política instrumental.
6. Modelos de voz/letras opcionales: utiliza MusicModelAssets para verificar archivos, MusicModelRuntime para comprobar la inferencia local y MusicSongModelAligner para efectuar la correspondencia entre la grabación y el idioma. Cuando el modelo produzca marcas válidas, actualiza los tiempos hápticos futuros con setModelLyricMarks(_:offset:after:); no vuelvas a reproducir pulsos anteriores. Para la calibración de los inicios de sonido, utiliza setCalibratedLyricMarks(_:after:).
7. Conecta las interrupciones y recuperaciones de la sesión de audio, los cambios de ruta de salida y el ciclo de vida de primer y segundo plano; consulta las llamadas setInterrupted, outputRouteDidChange, foregroundDidResume, recoverAfterOutputRouteIfPlaying y prepareForegroundManualResume de PlayerServiceIOS. Restaura la háptica una vez que se reanude realmente la reproducción; no fuerces el despertar del actuador para eludir la gestión del sistema.
8. Las pruebas en dispositivos físicos deberían cubrir como mínimo: primera reproducción, música instrumental, ausencia de letra, letra alineada, cambios rápidos de canción, pausa y reanudación, seek, bloqueo de pantalla, conexión y desconexión de auriculares, llamadas entrantes, regreso del segundo al primer plano y modo de bajo consumo. Evita afirmar que no se pierde ningún carácter, que no hay latencia o que no se pierde ningún fotograma antes de verificarlo en un dispositivo físico.

Lo anterior describe los puntos reales de integración de este proyecto. No es un tutorial de SDK que se pueda copiar y pegar directamente sin sus dependencias. Adapta los tipos de reproductor y el reloj multimedia de tu aplicación según los archivos fuente efectivos. El puente C de ONNX y los archivos de modelos son una integración adicional opcional, no una condición obligatoria para la respuesta háptica PCM básica.

### 5.3 Calidad de alineación, idiomas mixtos y reutilización

La implementación actual verifica los resultados mediante las huellas de la grabación y de la letra y almacena en caché los datos intermedios de separación de voz; las pistas de canto de Kim y el estado de alineación SOFA se identifican por separado. La alineación del modelo selecciona los tiempos según las pronunciaciones conocidas, la evidencia acústica y los límites fiables. Los idiomas mixtos se adaptan en la capa de pronunciación sin modificar por iniciativa propia la letra original mostrada. Los fragmentos para los que no se haya establecido una ruta fiable conservan sus marcas temporales originales o se señalan como indeterminados; no se deben inventar resultados de alineación para mejorar el porcentaje de finalización. Las pistas de audio independientes deben validar la huella de la grabación y la del modelo de separación para evitar utilizar por error versiones diferentes de una canción con el mismo nombre.

Los dos indicadores próximos al nombre del intérprete muestran por separado el progreso de la separación y de la alineación de letras. El modo de canto se habilita cuando se han validado las pistas Kim de voz y acompañamiento correspondientes a la grabación y el motor de reproducción local está listo; no exige alinear las letras.

## 6. Ajustes, diagnóstico y privacidad

- Se admite la reproducción local y la importación iniciada por el usuario; el número de canciones no se limita a los espacios vacíos de la página principal.
- Los ajustes incluyen tema e idioma; el modo claro u oscuro puede seguir al sistema o cambiarse manualmente. La interfaz incluye chino simplificado y tradicional, inglés, japonés, coreano, francés, alemán, español, portugués y ruso.
- Las letras en pantalla completa utilizan por defecto el modo A si hay texto original en un idioma extranjero; si solo existe la pista en chino, se utiliza la pista disponible. El usuario puede cambiar manualmente entre las opciones reales de cada canción, como 文/A, bilingüe o romanización. Se conserva la selección manual.
- Los registros de alineación de letras contienen modelo, fase, motivo, evidencia, éxitos y fallos, procedencia temporal e información de líneas/caracteres. Permiten exportar JSON estructurado; los campos originales históricos, la letra original y los tiempos no se reescriben al cambiar el idioma de la interfaz.
- Los modelos vocales y la alineación de letras se ejecutan localmente. Al asociar letras o portadas en línea, se envía la información de consulta necesaria a los servicios correspondientes; estar sin conexión o experimentar un error de red no implica que la reproducción local deje de funcionar. No subas datos no autorizados ni registros de diagnóstico completos que contengan información privada.
- El indicador de almacenamiento se divide en seis categorías: canciones locales, caché de procesamiento de audio, caché de imágenes, otras cachés, archivos de modelos y datos de la aplicación. Los modelos y las pistas separadas suelen ocupar mucho más que el IPA. Eliminar la caché no equivale a eliminar el audio original; evita borrar por error los directorios model o 音乐.
- No se impone un límite de 60Hz; la visualización utiliza presentación nativa e interpolación temporal de Core Animation, adaptadas a la pantalla y las capacidades del sistema. Superar las pruebas geométricas o de casos de código no demuestra 120Hz ni ausencia de pérdida de fotogramas en dispositivos reales. El estado térmico del sistema, el segundo plano, la frecuencia de actualización de pantalla y el cálculo de los modelos pueden afectar a la experiencia real.

## 7. Compilación y desarrollo

- Utiliza macOS y Xcode. La versión actual se compiló en configuración Release con el SDK de iOS 27.3 de Xcode. La compatibilidad de los dispositivos depende del destino de implementación real, las API del sistema y la disponibilidad de las funciones.
- Abre ios/MusicHapticEngine.xcworkspace y selecciona el esquema MusicHapticEngine.
- El producto es HapticEngine.app y el Bundle ID se define en Config/AppIdentity.xcconfig. Puedes elegir tu propia firma de desarrollo y tus dispositivos; no copies credenciales de firma de otras personas.
- Los ajustes MHE_APP_NAME / MHE_BUNDLE_IDENTIFIER definen el nombre visible y el Bundle ID. El nombre visible es 触感引擎; el Bundle ID de desarrollo puede usar .dev. No incluyas tokens personales, credenciales privadas ni información de dispositivos en los commits.
- Una vez compilado, firma e instala según sea necesario. Un IPA sin firmar generado en Release no obtiene automáticamente los servicios de firma de Apple ni los permisos de publicación en App Store.
- Los modelos y las canciones no son recursos de compilación de Package o IPA; cada usuario debe importarlos según las secciones 3 y 4.
- Las pruebas de regresión están en Tests; los resultados de compilación y pruebas verificados se documentan en [CHANGELOG.md](CHANGELOG.md). Hay que validar por separado el rendimiento real del dispositivo y los resultados del modelo.

Este proyecto ofrece tres páginas principales, importación y reproducción local, búsqueda anónima de letras y carátulas, procesamiento de modelos, letras a pantalla completa y fondo fluido. Los pesos se importan por separado. Consulta el [informe de revisión de fuentes](SOURCE-REVIEW.md).

## 8. Tecnología original y declaración de derechos de autor

**© 2026 粗糙的鹿包 / Clumsy Fawn**. El nuevo código original de programa, las expresiones visuales e interactivas originales y la documentación técnica original cuya autoría se haya confirmado en este proyecto gozan de los derechos de autor aplicables. Los créditos del proyecto también registran la colaboración de ChatGPT en el desarrollo con IA y la documentación; esto no se presenta como un derecho exclusivo de ChatGPT sobre derechos de terceros ni sobre este proyecto, ni implica un respaldo del proyecto por OpenAI. Las siguientes contribuciones originales al desarrollo se enumeran según su importancia para el núcleo del proyecto (se refieren exclusivamente a las implementaciones nuevas de este proyecto, sin reivindicar por ello derechos exclusivos sobre algoritmos generales, modelos, marcos de Apple o implementaciones preexistentes de terceros):

1. Señal háptica musical y correspondencia rítmica: implementación del análisis de audio PCM y su correspondencia con la intensidad háptica, nitidez, ritmo de notas y crestas y valles de energía; control independiente y combinación de múltiples capas de pulsos vocales, háptica de acompañamiento y ritmo continuo.
2. Sincronización temporal entre pronunciación y háptica: marcas hápticas por unidad de pronunciación, calibración de inicios de letras, actualización de cronología, programación de transitorios pendientes, unificación del tiempo de reproducción y del reloj háptico, además de estrategias hápticas para música sin letra e instrumental.
3. Funcionamiento y recuperación del motor háptico: control de activación según el estado de salida de audio, pausa/reanudación, seek, interrupciones de audio, cambios de ruta de salida, recuperación entre primer y segundo plano y gestión del ciclo de vida de las colas hápticas pendientes y de las marcas confirmadas.
4. Integración de modelos locales y ampliaciones de alineación: verificación de versiones/hashes de modelos de separación, integración de configuraciones de modelos SOFA para cuatro idiomas, adaptación de entradas de pronunciación multilingüe, validación de límites entre líneas, diagnóstico preciso de resultados acústicos no confirmados, almacenamiento de marcas temporales válidas y procesamiento incremental.
5. Caché y reutilización de pistas de voz/acompañamiento: huellas SHA-256 de las grabaciones y los modelos de separación, verificación de pistas, estados independientes de alineación y separación, gestión de archivos y estrategias de puntos de control.
6. Nuevas interfaces, iconos e interacciones de la aplicación independiente: tarjetas de biblioteca local, colores del tema, efectos independientes por capas sobre los iconos existentes, coordinación nativa de anillos y texto de los tres niveles rítmicos, visualización de categorías de almacenamiento, interfaz multilingüe y presentación del acuerdo de uso y del diagnóstico.
7. Descripción original del proyecto, casos de regresión, documentación de desarrollo y nuevo código fuente; la evidencia de atribución se basa en el contenido efectivo de archivos, historial de versiones y registro de cambios.

Lo anterior no es una declaración de patentes, un certificado de registro de derechos de autor de software ni una transferencia de derechos sobre código abierto preexistente. HapticEngine es un producto con una identidad de ejecución independiente, pero actualmente el repositorio todavía contiene código fuente reutilizado y derivado de reproductores de código abierto anteriores. Se conservan los derechos de autor, las licencias y los avisos obligatorios de sus autores y colaboradores originales; el código de terceros no se declara original de este proyecto.

### Licencias de código abierto y de terceros

Los archivos LICENSE (GNU AGPL-3.0-or-later), COPYING, ThirdPartyNotices/ y otros relativos a la licencia general del código fuente actual constituyen la base de licenciamiento. Al distribuir código fuente, versiones modificadas o ejecutables, deben respetarse las condiciones de las licencias efectivamente aplicables. No pueden suprimirse por ello las autorizaciones originales, los avisos de derechos de autor, las indicaciones de modificaciones ni las licencias que sean necesarios. La base del reproductor anterior está relacionada con Coda (Wow-CaiCai y sus colaboradores), Kumone (missuo y sus colaboradores), entre otros; consulta el directorio de licencias de terceros. Esta mención no implica que sus autores hayan participado en el nuevo desarrollo háptico de este proyecto ni que lo respalden.

Apple Core Haptics, AVFoundation, SwiftUI, UIKit y Metal son tecnologías de la plataforma Apple. ONNX Runtime es un marco externo de inferencia; el proyecto utiliza el XCFramework 1.22.0. Este paquete de revisión de fuentes añade la [LICENSE](ThirdPartyNotices/ONNXRuntime-1.22.0-LICENSE.txt) y los [ThirdPartyNotices](ThirdPartyNotices/ONNXRuntime-1.22.0-ThirdPartyNotices.txt) de la etiqueta oficial v1.22.0 de Microsoft. Antes de publicar un repositorio o sus binarios, debe verificarse la procedencia del binario concreto y los permisos de todas las dependencias; no basta con describirlo como «código abierto». Consulta https://github.com/microsoft/onnxruntime .

Kim Vocal 2, UVR 9482, los pesos de SOFA, los diccionarios de pronunciación y otros modelos de terceros no son modelos originales de este proyecto; convertirlos o integrarlos no otorga automáticamente los derechos de autor de los modelos originales. Se deben verificar por separado las licencias originales y las condiciones de redistribución de cada modelo y diccionario. Los derechos de la música, las letras, las portadas y los nombres de plataformas externos pertenecen a sus respectivos titulares; este proyecto no concede sublicencias de uso.

Se conservan LICENSE, COPYING y ThirdPartyNotices ya existentes. Se añadieron la licencia y los avisos de la etiqueta oficial de ONNX Runtime, pero aún hay que revisar la procedencia y los derechos del binario concreto. Las licencias de redistribución de todos los pesos enumerados todavía no se han verificado individualmente; no se distribuyen pesos en el paquete de código fuente ni en el IPA. Consulta la [revisión de licencias de los pesos](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md) para conocer las pruebas públicas y los puntos pendientes. No se deben incluir música comercial, cuentas de plataformas, claves o datos de diagnóstico privados en un repositorio público de GitHub.

## 9. Comentarios y localización de problemas

Al comunicar un problema, se recomienda adjuntar la versión y Build de la aplicación, la versión del sistema del dispositivo, si la háptica está activa, el formato de música real (sin adjuntar grabaciones que no estés autorizado a distribuir), el resultado de la verificación de archivos de modelos, el motivo correspondiente de los registros de alineación, los pasos de la operación y una grabación de pantalla. En problemas de animación, especifica la página, la operación (pulsar/desplazarse/volver/recuperación tras la cortina de notificaciones), el tema, el idioma y si hay música reproduciéndose o algún modelo ejecutándose en segundo plano. Esta información facilita localizar el código y el estado real de reproducción, y evita crear reglas sobreajustadas específicamente a una sola canción.

---

Página del desarrollador: https://github.com/svip1321

## 10. Proyectos de origen, procedencia técnica y licencias

Estos proyectos proporcionan bases o referencias para la reproducción, la interfaz, las letras y el procesamiento de modelos. Se conservan los avisos originales y las licencias aplicables. Las nuevas funciones hápticas, la integración de modelos y las animaciones se distinguen de las partes heredadas y adaptadas. La licencia del código no autoriza la redistribución de pesos.

**Alcance de la interfaz:** Las nuevas pantallas de Inicio, Ajustes y Acuerdo, el tema y los movimientos coordinados son aportaciones de este proyecto. Las letras a pantalla completa y el detalle del reproductor conservan adaptaciones de renderizado, estructura y transiciones. Los controles conservados, incluido el minirreproductor, también tienen implementaciones o referencias previas: se reconoce su procedencia y licencia reales sin atribuir las pantallas diseñadas de nuevo a los proyectos anteriores.

| Proyecto | Uso / relación | Licencia o estado de revisión |
| --- | --- | --- |
| [Coda](https://github.com/Wow-CaiCai/Coda) | Código de reproducción heredado y controles conservados (derivados) | AGPL-3.0-or-later |
| [Kumone](https://github.com/missuo/kumone) | Origen de la base derivada | LGPL-3.0 |
| [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) | Reproducción iOS (integrada) | MIT |
| [MeloX](https://github.com/youshen2/MeloX) | Renderizado y transiciones de letras a pantalla completa/detalle del reproductor (adaptados); referencias de controles conservados | GPL-3.0-only |
| [BetterLyrics](https://github.com/jayfunc/BetterLyrics) | Fondos fluidos (referencia) | Véanse los avisos de origen |
| [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper) | Búsqueda y descodificación de letras (integración/referencia) | Apache-2.0 |
| [Beans-Music](https://github.com/XIaodou0416/Beans-Music) | Protocolos anónimos de letras y carátulas (adaptados) | MIT |
| [Lucide](https://github.com/lucide-icons/lucide) | Iconos (referencia/adaptación) | ISC |
| [Kim Vocal 2](https://github.com/KimberleyJensen/kmdx-net_music-source-separation) | Separación de voz y acompañamiento | Redistribución de pesos exactos no verificada |
| [Ultimate Vocal Remover (UVR)](https://github.com/Anjok07/ultimatevocalremovergui) | Referencia de modelos de separación | MIT (GUI); Redistribución de pesos exactos no verificada |
| [SOFA](https://github.com/qiuqiao/SOFA) | Alineación de fonemas | Redistribución de pesos exactos no verificada |
| [ONNX Runtime 1.22.0](https://github.com/microsoft/onnxruntime) | Inferencia local | MIT |
| [Apple Core Haptics](https://developer.apple.com/documentation/corehaptics) | Marco háptico del sistema | Apple SDK |

El [índice de terceros](ThirdPartyNotices/README.md) conserva las procedencias históricas y los avisos completos; la [revisión de licencias de pesos](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md) detalla los modelos en cuatro idiomas. Los avisos históricos no describen funciones actuales de la aplicación.

### A todas las personas que contribuyen al código abierto

Cada línea de código compartida con generosidad puede convertirse en el comienzo del sueño de otra persona. Music Haptic Engine no habría llegado hasta aquí sin quienes, aun sin conocernos, han decidido compartir su conocimiento y pasión con el mundo.

Gracias a cada proyecto de origen, a cada responsable de mantenimiento y a cada persona que contribuye. Sobre los cimientos que habéis construido, hemos podido transformar nuestro amor por la música en un calor que se siente en la punta de los dedos.

Que este espíritu del código abierto siga transmitiéndose y permita que la música no solo se escuche, sino también se sienta.
