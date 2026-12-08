# Lock In

**Lock In** est une application web de suivi du temps de travail et de concentration. Elle aide à organiser les sessions, visualiser ses habitudes et garder le rythme, seul ou avec ses amis.

Application en ligne : [hytioz.github.io/LockIn](https://hytioz.github.io/LockIn/)

## Fonctionnalités

- **Chronomètre de concentration** avec modes chronomètre, Pomodoro et durée personnalisée, ainsi que pause et reprise.
- **Sessions de travail** avec titre, projet, catégorie, notes, durée et preuve facultative.
- **Vue d’ensemble** avec objectifs quotidiens et hebdomadaires, sessions récentes, activité, répartition par projet, bloc-notes et graphique Daily Focus.
- **Projets, calendrier et rapports** pour suivre le temps et consulter son historique.
- **Progression personnelle** avec niveaux, XP, séries, quêtes et récompenses.
- **Fonctions sociales** : amis, profils, sessions partagées, commentaires, Kudos et présence.
- **Personnalisation** avec thèmes sombre, clair et coloré, langue et photo de profil recadrable.
- **Interface adaptative** pour ordinateur et téléphone.

## Technologies

Lock In est une application web statique en HTML, CSS et JavaScript. Supabase fournit l’authentification, la base de données, le stockage des photos et certaines fonctions sociales en temps réel. Le site est publié avec GitHub Pages.

## Lancer le projet

Comme il s’agit d’un site statique, aucun processus de compilation n’est nécessaire. Ouvre `index.html` dans un navigateur ou sers le dossier avec un serveur HTTP local. L’authentification et les fonctions synchronisées nécessitent une configuration Supabase valide dans `supabase-config.js`.

Pour publier une mise à jour sur GitHub Pages :

```bash
git add .
git commit -m "Describe the update"
git push origin main
```

Le déploiement se déclenche ensuite dans GitHub Actions.

## Configuration Supabase

Le schéma de base et les migrations SQL se trouvent dans `supabase/`. Pour installer le projet sur une nouvelle instance Supabase :

1. Crée un projet Supabase.
2. Applique le schéma `supabase/schema.sql` ou exécute les migrations nécessaires dans l’ordre depuis `supabase/migrations/`.
3. Renseigne l’URL du projet et sa clé publique dans `supabase-config.js`.
4. Configure les URL d’authentification et de redirection dans les réglages Supabase pour inclure l’URL GitHub Pages du site.

La clé présente dans le navigateur doit être une clé publique Supabase. Ne place jamais de clé `service_role` dans les fichiers du site.

## Structure principale

- `index.html` : point d’entrée de l’application.
- `app.js` : vues, interactions, chronomètre et logique de l’application.
- `styles.css`, `redesign.css`, `level-frames.css` : styles et mise en page.
- `i18n.js` : textes et traduction de l’interface.
- `supabase-config.js` : configuration publique de Supabase.
- `supabase/` : schéma et migrations SQL.
- `.github/workflows/` : déploiement GitHub Pages.
