require('dotenv').config();

const express = require('express');
const helmet = require('helmet');
const session = require('express-session');
const pgSessionFactory = require('connect-pg-simple');

const port = process.env.PORT || 3000;

// Secrets récupérés depuis Vault (SESSION_SECRET, identifiants
// PostgreSQL dynamiques) avant tout le reste -- voir
// app/backend/README.md#vault et vault/README.md. `db.js`/les routes ne
// sont require (et donc n'exécutent leur code de module, dont la
// création du pool `pg`) qu'une fois ces variables renseignées : garder
// ces modules inchangés plutôt que de les faire dépendre explicitement de
// Vault.
async function main() {
  const { loadSecrets } = require('./vault');
  const { sessionSecret, databaseUrl } = await loadSecrets();
  process.env.SESSION_SECRET = sessionSecret;
  process.env.DATABASE_URL = databaseUrl;

  const { pool } = require('./db');
  const authRoutes = require('./routes/auth');
  const adminRoutes = require('./routes/admin');

  const app = express();

  // Nécessaire pour que req.secure / req.ip reflètent la vraie requête
  // client plutôt que la connexion locale Nginx -> Node : le TLS se
  // termine chez Nginx (voir nginx/snippets/tls-hardening.conf), la
  // connexion Nginx -> ce process est en clair sur 127.0.0.1. Sans ceci,
  // le cookie de session "secure" ne serait jamais envoyé (Express le
  // croirait servi en HTTP) et req.ip renverrait l'IP de Nginx, pas celle
  // du client.
  app.set('trust proxy', 1);

  // CSP/HSTS/X-Frame-Options/Referrer-Policy désactivés ici et laissés à
  // Nginx (nginx/snippets/security-headers.conf, posés au niveau server
  // donc déjà appliqués sur /api/) -- découvert en Phase 7 (scan d'en-têtes) :
  // avec helmet() sans option, ces 4 en-têtes étaient posés EN DOUBLE avec
  // des valeurs contradictoires sur toute réponse passée par Nginx (ex.
  // X-Frame-Options: SAMEORIGIN via helmet vs DENY via Nginx, deux
  // Content-Security-Policy différentes sur la même réponse). Nginx est la
  // source de vérité unique pour ces 4-là (il couvre aussi le site
  // statique, que helmet ne voit jamais) ; helmet garde tout le reste par
  // défaut (COOP/CORP/Origin-Agent-Cluster/dns-prefetch/X-Download-Options/
  // nosniff/X-Permitted-Cross-Domain-Policies/X-XSS-Protection), qui
  // n'existent nulle part côté Nginx. Voir security/README.md (Phase 7).
  //
  // Les 5 règles "good_helmet_checks" ci-dessous confirment que helmet()
  // ajoute bien ces en-têtes -- pas des problèmes, mal classées "Blocking"
  // par le pack Semgrep. `helmet_feature_disabled` signale la désactivation
  // elle-même, volontaire et justifiée juste au-dessus. Voir
  // app/backend/README.md#sast.
  app.use(
    // nosemgrep: ajinabraham.njsscan.good.good_helmet_checks.helmet_header_dns_prefetch,ajinabraham.njsscan.good.good_helmet_checks.helmet_header_ienoopen,ajinabraham.njsscan.good.good_helmet_checks.helmet_header_nosniff,ajinabraham.njsscan.good.good_helmet_checks.helmet_header_x_powered_by,ajinabraham.njsscan.good.good_helmet_checks.helmet_header_xss_filter,ajinabraham.njsscan.headers.header_helmet_disabled.helmet_feature_disabled
    helmet({
      contentSecurityPolicy: false,
      hsts: false,
      frameguard: false,
      referrerPolicy: false,
    })
  );
  app.use(express.json());

  const PgSession = pgSessionFactory(session);
  // `domain` et `expires` volontairement absents : voir
  // app/backend/README.md#sast pour pourquoi (portée de cookie la plus
  // étroite possible, `maxAge` préféré à `expires`). `path` en revanche
  // fixé explicitement ci-dessous suite au même scan.
  app.use(
    // nosemgrep: ajinabraham.njsscan.headers.header_cookie.cookie_session_no_domain,javascript.express.security.audit.express-cookie-settings.express-cookie-session-no-domain,javascript.express.security.audit.express-cookie-settings.express-cookie-session-no-expires
    session({
      store: new PgSession({ pool, createTableIfMissing: true }),
      name: 'sid',
      secret: process.env.SESSION_SECRET,
      resave: false,
      saveUninitialized: false,
      cookie: {
        httpOnly: true,
        secure: true,
        sameSite: 'lax',
        path: '/',
        maxAge: 1000 * 60 * 60 * 2, // 2h
      },
    })
  );

  app.get('/health', async (_req, res) => {
    try {
      await pool.query('SELECT 1');
      res.json({ status: 'ok', db: 'ok' });
    } catch (err) {
      res.status(503).json({ status: 'ok', db: 'unreachable' });
    }
  });

  app.use('/auth', authRoutes);
  app.use('/admin', adminRoutes);

  // Handler d'erreur générique : jamais renvoyer un message d'erreur ou
  // une stack trace au client (fuite d'information sur l'implémentation)
  // -- seul le log serveur reçoit le détail.
  // eslint-disable-next-line no-unused-vars
  app.use((err, _req, res, _next) => {
    console.error(err);
    res.status(500).json({ error: 'internal_error' });
  });

  // 127.0.0.1 uniquement : le backend ne doit jamais être atteignable
  // directement depuis le réseau, seul Nginx (reverse proxy local) doit
  // pouvoir lui parler. Voir app/backend/README.md.
  app.listen(port, '127.0.0.1', () => {
    console.log(`backend listening on 127.0.0.1:${port}`);
  });
}

main().catch((err) => {
  console.error('Échec du démarrage (secrets Vault) :', err);
  process.exit(1);
});
