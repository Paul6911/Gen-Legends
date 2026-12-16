# Gen Legends — configuration Supabase

Le jeu est hébergé en statique sur GitHub Pages. Supabase fournira l'authentification et la base de données en ligne.

## 1. Créer le projet
1. Crée un compte sur https://supabase.com/ puis un projet.
2. Choisis un mot de passe de base de données et conserve-le en lieu sûr.
3. Dans le projet, ouvre **SQL Editor**, colle le contenu de `supabase/schema.sql`, puis exécute-le.

## 2. Récupérer les paramètres publics
Dans **Project Settings → API** (ou **Connect** selon l'interface), copie :
- l'URL du projet ;
- la clé **publishable** (ou l'ancienne clé anon).

Ces deux valeurs peuvent être utilisées dans le navigateur. Ne publie jamais la clé `service_role` et ne la mets jamais dans le jeu.

## 3. Créer un code cadeau
Dans SQL Editor, exécute une requête comme celle-ci en remplaçant le code et la récompense :

```sql
insert into public.gift_codes (code_hash, fragments_reward, max_uses)
values (
  encode(digest('TONCODESECRET', 'sha256'), 'hex'),
  250,
  100
);
```

Le code brut n'est pas conservé dans la table : seule son empreinte est enregistrée. `max_uses = 100` limite le nombre total de réclamations. Mets `null` pour une utilisation totale illimitée. Pour désactiver un code : `update public.gift_codes set active = false where code_hash = encode(digest('TONCODESECRET','sha256'),'hex');`

## Sécurité
- Les profils publics ne contiennent que des statistiques publiques.
- Les demandes d'amis sont limitées aux deux joueurs concernés.
- Les codes ne sont ni listables ni modifiables depuis le navigateur.
- La fonction de réclamation attribue les fragments côté serveur et bloque les doubles utilisations.
- N'utilise jamais la clé secrète `service_role` dans le code client.

## 4. Activer les codes de chance permanente

Après avoir exécuté `supabase/schema.sql`, ouvre **SQL Editor**, colle le contenu de `supabase/luck-codes.sql`, puis exécute-le. Cette migration ajoute un multiplicateur de chance permanent au profil et enregistre les utilisations côté serveur.

Codes créés :
- `GENLUCKX5` : multiplie la chance par 5.
- `GENLUCKDIV30` : divise la chance par 30.

Chaque code ne peut être utilisé qu'une fois par compte. L'effet reste enregistré dans le profil Supabase, même après déconnexion ou changement d'appareil. Les effets des codes se cumulent. Un code supplémentaire de chance ×500 est disponible sans être affiché dans l'onglet Codes.


## 5. Badges publics et chat entre joueurs

Après avoir exécuté les migrations précédentes, ouvre **SQL Editor**, colle le contenu de `supabase/social-chat-and-badges.sql`, puis exécute-le. Cette migration ajoute le badge équipé au profil public et crée le chat global en temps réel.

- Le badge équipé apparaît sur le profil public et dans les messages du chat.
- Le chat est réservé aux joueurs connectés ; les messages sont limités à 300 caractères et un délai anti-spam est appliqué côté serveur.
- Les messages sont visibles par les autres joueurs connectés. Ne partage jamais d'informations personnelles dans le chat.


## 6. Débloquer le badge OWNER

Après les migrations précédentes, ouvre **SQL Editor**, colle le contenu de `supabase/owner-badge.sql`, puis exécute-le. Le code OWNER est vérifié côté serveur et n'est pas stocké en clair dans le site. Il faut être connecté pour le réclamer. Le badge est ensuite permanent et peut être équipé dans Profil → Badges & Achievements.


## 7. Classements et collections publiques

Après avoir exécuté les migrations précédentes, ouvre **SQL Editor**, colle le contenu de `supabase/leaderboard-public-collections.sql`, puis exécute-le.

- Les profils publient la liste des cartes possédées et leurs quantités, ainsi que les nombres de cartes rares et de Monarques.
- L'onglet Joueurs affiche les classements par niveau, cartes rares, Monarques et cartes découvertes.
- Un clic sur le pseudo dans le classement ou le chat ouvre le profil public détaillé avec les cartes et badges débloqués.
- Les cartes et statistiques d'un joueur déjà inscrit seront publiées lors de sa prochaine connexion au jeu.

## 8. Comptes créateurs Poumblo et Pako27

Après les migrations précédentes, ouvre **SQL Editor**, colle le contenu de `supabase/creator-accounts.sql`, puis exécute-le. La migration attribue le titre **CRÉATEUR & CHEF** aux deux identifiants joueur exacts `GL-C04E2936` et `GL-03F8A32A`. Le statut est protégé côté base de données afin qu'un joueur ne puisse pas se l'attribuer lui-même.

Le titre apparaît sur les profils publics, dans la recherche de joueurs, le classement et à côté du pseudo dans le chat.


## 9. Administration des créateurs

Après avoir exécuté la migration des comptes créateurs, exécute aussi `supabase/creator-admin-actions.sql` dans SQL Editor. Elle ajoute le panneau d'administration réservé aux deux comptes créateurs : attribution de gemmes, boosters, XP, niveaux, cartes et multiplicateurs de chance permanents, suppression des messages et mute temporaire dans le chat. Pour la chance, saisir `5` applique un multiplicateur ×5 supplémentaire. Les actions sont vérifiées par des fonctions SQL sécurisées côté Supabase et enregistrées dans un journal d'administration. Si cette migration a déjà été exécutée, relance la version mise à jour pour ajouter la fonction de boost de chance. Les récompenses envoyées déclenchent aussi une notification personnelle au joueur, affichée dans un encadré doré en temps réel. Le pseudo du créateur qui envoie le cadeau est affiché dans le titre doré de la notification.

## 10. Bannissements et nom de l'administrateur sur les cadeaux

La migration `supabase/creator-bans-and-gift-senders.sql` ajoute le bannissement temporaire ou permanent et le débannissement depuis le panneau des créateurs. Saisis `0` jour pour un bannissement permanent. Les comptes créateurs ne peuvent pas être bannis depuis ce panneau.

Elle ajoute aussi le pseudo du créateur à chaque notification dorée de récompense. Les bannissements sont vérifiés côté base de données : les comptes bannis ne peuvent plus utiliser le chat ni accéder à leurs sauvegardes. Les sessions sont révoquées et Supabase Auth bloque les nouvelles connexions pendant la durée du bannissement.

Après avoir exécuté cette migration, actualise le jeu avec Ctrl+Maj+R. Si le projet possède déjà une migration de bannissement équivalente, cette migration peut être réexécutée sans supprimer les comptes ni les sauvegardes.



## Badge OWNER réservé aux administrateurs

La migration `supabase/owner-badge.sql` réserve le badge OWNER aux comptes ayant le rôle administrateur créateur. Les autres comptes ne peuvent ni le débloquer ni l'équiper. La règle est vérifiée côté Supabase.
