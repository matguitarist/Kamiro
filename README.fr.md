# Kamiro

> [English version](README.md)

Vos fichiers à la façon du Finder, avec les réflexes de l’Explorateur de fichiers Windows. Kamiro est un gestionnaire de fichiers natif pour macOS 26 qui garde l’allure Liquid Glass du Finder tout en ajoutant ce qui manque aux anciens utilisateurs Windows : un vrai couper-coller, une barre d’adresse éditable, des colonnes détaillées, la taille des dossiers, l’analyse d’espace disque, les Propriétés et un menu contextuel complet.

**[Télécharger Kamiro](https://github.com/matguitarist/Kamiro/releases/latest/download/Kamiro.dmg)** · macOS 26 ou plus récent.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/browse-dark.webp">
  <img src="docs/screenshots/browse-light.webp" alt="Vue détaillée de Kamiro avec barre d’adresse éditable, barre latérale et colonnes">
</picture>

## Fonctionnalités

- **Vues et navigation :** présentations par détails, icônes et colonnes avec onglets, boutons Précédent/Suivant/Parent, fil d’Ariane et barre d’adresse où saisir ou coller n’importe quel chemin.
- **Vrai Couper-Coller :** `⌘X` / `⌘V` estompe les éléments coupés et les déplace au collage, en plus de copier, dupliquer, renommer, créer un fichier ou dossier, mettre à la corbeille, suivre la progression et annuler.
- **Menu contextuel complet :** Nouveau fichier, Copier le chemin, Ouvrir dans le terminal (Terminal, iTerm2, Ghostty, Warp, Kitty, Alacritty, Rex), Compresser, Extraire ici, Convertir et Propriétés.
- **Taille des dossiers et espace disque :** calcule la taille allouée des dossiers (en ne comptant les liens physiques qu’une seule fois) et inclut un analyseur d’espace disque interactif.
- **Essentiels macOS :** Coup d’œil (`Espace`), étiquettes, regroupement, choix des colonnes, iCloud Drive et volumes externes, liens symboliques (relatifs et absolus) et filtrage instantané.
- **Français et anglais :** suit macOS ou se choisit dans les Réglages, avec mises à jour automatiques Sparkle.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/icons-dark.webp">
  <img src="docs/screenshots/icons-light.webp" alt="Vue en icônes de Kamiro">
</picture>

## Compiler

```zsh
./build.sh --open     # compile, signe et installe ~/Applications/Kamiro.app, puis l’ouvre
swift test --scratch-path ~/Library/Developer/Kamiro/test-build
tools/selftest.sh
```

## Crédits

Kamiro s’inspire d’[explorer-macos](https://github.com/preslav-panayotov/explorer-macos), de [PowerClick](https://powerclick.kilicov.dev/) et d’autres projets semblables ; tout son code est original. Voir [docs/INSPIRATIONS.md](docs/INSPIRATIONS.md).

## Licence

[MIT](LICENSE).
