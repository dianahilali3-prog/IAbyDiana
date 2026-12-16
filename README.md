# IA by Diana

Application iOS (SwiftUI, iOS 26, iPhone 17 Pro Max) : génération d'images et de vidéos en local, transformation vidéo (visage, décor, voix), montage, agent IA.

> ⚠️ **Le code n'a pas encore été compilé.** Il a été écrit sans Mac. Les signatures des dépendances (MLX, Mobile-O, WhisperKit, TTSKit, diffusers) ont été vérifiées dans leur code source réel, mais la première compilation dans Xcode peut révéler des erreurs. Voir « Incertitudes » plus bas.

---

## 1. État réel des fonctionnalités

| Fonction | Moteur | Local ? | Statut |
|---|---|---|---|
| Image texte → image | **Mobile-O** (MLX, ~1,5 Go, téléchargé dans Réglages) | ✅ illimité | Code repris tel quel du dépôt officiel |
| Image (alternative) | **Image Playground** d'Apple | ✅ | Styles imposés par Apple : animation, illustration, croquis |
| Édition d'image | Image Playground (image + texte) | ✅ | Mobile-O public n'a pas de fonction d'édition |
| Vidéo « Diana Motion » (par défaut) | Moteur maison : images clés IA, sujet détouré (Vision), décor animé, caméra en profondeur, particules selon le prompt (pluie, neige, magie, feu, nuit, soleil, brume, vent), transitions par morphing (flux optique), 2 à 15 s en 1024×1024 | ✅ illimité, 100 % iPhone | Animation d'images IA, pas un réseau vidéo entraîné. S'adapte à tes goûts avec 👍/👎 (réglages de mouvement), ne « devient » pas un générateur neuronal |
| Vidéo « Sora (iPhone) » | On-device Sora (Open-Sora 1.2 en CoreML) : vraie vidéo générative | ✅ illimité | 256×256 agrandi, ~2 s par clip, plusieurs minutes par clip ; ~11 Go téléchargés automatiquement (dès que la release `sora-v1` est complète) ; conçu pour iPhone 15 Pro, non testé sur 17 Pro Max |
| Vidéo « Animée (iPhone) » | Images Mobile-O + mouvements de caméra (Ken Burns) + fondus | ✅ illimité | Ce n'est **pas** une vraie vidéo générative (voir §2) |
| Vidéo « Générative (PC/Mac) » | **Wan 2.2 TI2V-5B** sur ton ordinateur (serveur `server/`) | ✅ sur ton réseau | Nécessite un PC avec GPU NVIDIA ≥ 24 Go ou un Mac Apple Silicon (lent) |
| Face swap | Géométrique (Vision + CoreImage), sans modèle | ✅ | Qualité limitée : aligne et fusionne le visage, pas de réalisme type deepfake |
| Face swap IA | **inswapper_128 + ArcFace** convertis en CoreML (~400 Mo) | ✅ | Conversion vérifiée (identique au modèle d'origine) ; pas encore exécuté sur iPhone |
| Changement de décor | Vision (segmentation personne) + image de fond ou fond généré par IA | ✅ | Fonctionne image par image |
| Transcription | **WhisperKit** 1.1.1 | ✅ | Détection de langue automatique |
| Nouvelle voix | **TTSKit (Qwen3-TTS 0.6B)** : fr, en, es, de, it, pt | ✅ | Pas d'arabe → voix système Apple pour l'arabe |
| Clonage de voix | **Chatterbox Multilingual** sur ton ordinateur | réseau local | Consentement obligatoire |
| Montage | AVFoundation : coupe, ordre, voix off, export MP4 | ✅ | |
| Agent IA | Apple Intelligence (FoundationModels) → sinon Mobile-O chat → sinon recherche seule | ✅ + web | Recherche via Wikipédia, DuckDuckGo Instant Answer, Wikimedia Commons |
| Consentement | Confirmation avant face swap / voix d'une vraie personne, journal local | ✅ | |

---

## 2. Décisions et compromis (ce qui a changé par rapport au rapport)

1. **CineMobile / S2DiT : pas de poids publics.** Je n'ai trouvé aucun modèle téléchargeable. Aucune vidéo générative réellement fiable ne tourne aujourd'hui en local sur iPhone.
   → **Solution fiable :** mode « Animée » 100 % iPhone (images IA + mouvement de caméra), et mode « Générative » sur ton PC/Mac avec Wan 2.2 (open source, Apache 2.0). Les vidéos longues sont faites de segments de 5 s enchaînés par leur dernière image.
2. **Face swap IA : inswapper_128.** La version 512 « live » n'est pas téléchargeable. La 128 l'est, et sa conversion en CoreML a été faite et vérifiée ici : mêmes sorties que l'original, à 0,00001 près.
   L'app le télécharge toute seule au premier lancement (publié automatiquement par GitHub Actions dans la release `faceswap-v1`).
   Sans modèle installé, l'app utilise le moteur géométrique.
3. **Supertonic Swift n'existe pas** (le dépôt annoncé renvoie 404).
   → **Remplacé par** TTSKit (Qwen3-TTS) d'Argmax, natif Swift.
4. **Recherche DuckDuckGo en « scraping » : bloquée** (page anti-robot).
   → **Remplacée par** des API officielles et gratuites : Wikipédia, DuckDuckGo Instant Answer, Wikimedia Commons (images libres, avec licence et auteur enregistrés).
5. **Licence Mobile-O : CC BY-NC-SA 4.0**, usage **non commercial** uniquement (voir `Vendor/NOTICE.md`). Si tu veux vendre l'app, il faut retirer Mobile-O et garder Image Playground.
6. **Mémoire :** une seule tâche lourde à la fois (file d'attente), vérification de la mémoire libre avant chaque tâche, entitlement `increased-memory-limit`, et déchargement de Mobile-O possible dans Réglages.

---

## 3. Installer l'app sur l'iPhone SANS Mac (Sideloadly, Windows ou Mac)

1. Sur GitHub, onglet **Actions** › dernier « iOS build & tests » › en bas, **Artifacts** › télécharge **IAbyDiana-ipa** (dézippe : tu obtiens `IAbyDiana.ipa`).
2. Installe **Sideloadly** (sideloadly.io) sur ton PC, branche l'iPhone en USB, glisse `IAbyDiana.ipa` dedans, entre ton identifiant Apple, clique **Start**.
3. Sur l'iPhone : Réglages › Général › VPN et gestion de l'appareil › fais confiance à ton identifiant ; active aussi Réglages › Confidentialité › **Mode développeur**.
4. Avec un identifiant Apple gratuit, l'app doit être réinstallée tous les 7 jours (Sideloadly peut le faire automatiquement) ; avec un compte développeur payant, 1 an.
5. Ouvre l'app : elle télécharge seule, une fois, tout ce qu'il lui faut (moteur d'images, face swap, voix ; ~4,5 Go). Garde-la ouverte en Wi-Fi pendant ce temps.

## 3 bis. Installation avec un Mac (Xcode)

Prérequis : Mac avec **Xcode 26**, ton iPhone en mode développeur, un compte Apple (gratuit ou payant).

```bash
brew install xcodegen
cd IAbyDiana
xcodegen generate
open IAbyDiana.xcodeproj
```

Dans Xcode :
1. Cible **IAbyDiana** → *Signing & Capabilities* → choisis ton **Team** (ou mets ton Team ID dans `DEVELOPMENT_TEAM` de `project.yml`).
2. Si Xcode refuse l'entitlement *Increased Memory Limit* avec un compte gratuit, supprime-le dans `project.yml` (section `entitlements`) et relance `xcodegen generate`.
3. Branche l'iPhone, sélectionne-le, puis **⌘R**.
4. Dans l'app : **Réglages → Modèles → Télécharger Mobile-O** (en Wi-Fi, ~1,5 Go). WhisperKit et Qwen3-TTS se téléchargent tout seuls au premier usage.

### Serveur optionnel (vidéo générative + clonage de voix)

Sur un PC/Mac du même Wi-Fi :

```bash
cd server
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
export DIANA_TOKEN="un-mot-de-passe-long"
uvicorn main:app --host 0.0.0.0 --port 8000
```

Dans l'app : **Réglages → Serveur**, active-le et saisis `http://IP-du-PC:8000` et le même jeton. Au premier appel, le serveur télécharge Wan 2.2 (~20 Go) et Chatterbox.

---

## 4. Tests par phase

Les tests sont dans `Tests/IAbyDianaTests/`. Lance-les avec **⌘U**, sur l'iPhone ou sur le simulateur iPhone 17 Pro Max.

| Phase | Fichier | Critère de réussite |
|---|---|---|
| 1. Socle | `Phase1_CoreTests` | Tâches lourdes en série, erreurs remontées, journal |
| 2. Diana Motion | `Phase2_DianaMotionTests` | Plan des scènes et effets, apprentissage 👍/👎 persistant, particules, vidéo de 12 s |
| 2. Image/vidéo | `Phase2_ImageVideoTests` | Vidéo Ken Burns de la bonne durée, un plan par ligne de prompt, PNG marqué IA ; Mobile-O 512² en < 30 s (ignoré si non téléchargé) |
| 3. Transformation | `Phase3_TransformTests` | Alignement de visage, erreur si aucun visage, durée conservée après changement de décor, voix française, arabe → voix système, consentement obligatoire, remplacement audio |
| 4. Agent | `Phase4_AgentTests` | Analyse Wikipédia / Instant Answer / Commons, routage d'intention, recherche réelle (ignorée sans réseau), agent toujours disponible |

GitHub Actions : `.github/workflows/ios.yml` compile l'app et lance les tests sur un Mac de GitHub ; `.github/workflows/faceswap-model.yml` produit le modèle de face swap.

---

## 5. Incertitudes (à vérifier à la première compilation)

- Noms exacts de certaines API Apple récentes : `FoundationModels` (cas de `availability`, `Tool`) et `ImagePlayground` (`ImageCreator`, concept `.image`).
- L'entitlement de mémoire étendue avec un compte développeur gratuit.
- Le face swap IA : la conversion est vérifiée, mais l'exécution CoreML sur iPhone et le rendu (128×128, donc un peu flou en gros plan) restent à voir.
- Le serveur Wan 2.2 : `from_pipe` combiné au déchargement CPU n'a pas été testé sur GPU.
- La qualité visuelle du face swap géométrique (le moteur de secours) : nettement inférieure au modèle IA.
- Le runner `macos-26` de GitHub Actions doit être disponible pour ton compte.

## 6. Licences

- Code de l'app : à toi.
- `Vendor/MobileO` : CC BY-NC-SA 4.0 (Amshaker/Mobile-O), non commercial.
- inswapper_128 / ArcFace (InsightFace) : usage non commercial.
- WhisperKit / TTSKit : MIT. Qwen3-TTS : Apache 2.0. Wan 2.2 : Apache 2.0. Chatterbox : MIT.
- Images téléchargées par l'agent : licence et auteur enregistrés dans un fichier `.txt` à côté de chaque image.
