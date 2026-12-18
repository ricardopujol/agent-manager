'use strict';
// Tables shared by shell-guard.test.js and shell-guard.property.test.js (not a test file itself).
// Written out here, not read from shell-guard.js, so a dropped option in the guard fails a row.

const DOCKER_VALUE_OPTS = ['-H', '--host', '-c', '--context', '--config', '-l', '--log-level', '--tlscacert', '--tlscert', '--tlskey',
  '--root', '--url', '--connection', '--storage-driver'];
const DOCKER_BOOL_OPTS = ['-D', '--debug', '--tls', '--tlsverify'];
const COMPOSE_VALUE_OPTS = ['-f', '--file', '-p', '--project-name', '--project-directory', '--env-file', '--profile', '--ansi', '--parallel', '--progress'];
const COMPOSE_BOOL_OPTS = ['--compatibility', '--dry-run', '--verbose', '--no-ansi', '--skip-hostname-check', '--all-resources'];
// Denied on their own, whichever global options come first.
const DOCKER_DENIED = ['system prune -f', 'volume rm x', 'volume prune', 'rm -f x', 'container rm --force x', 'buildx prune -af'];
const COMPOSE_DENIED = ['down -v', 'down --volumes', 'down -vt0', 'down -v=true'];

// Every spelling that carries a value: `--opt v`, `--opt=v`, `-o v`, `-ov`.
const valueForms = (o) => (o.startsWith('--') ? [`${o} v`, `${o}=v`] : [`${o} v`, `${o}v`]);

module.exports = { DOCKER_VALUE_OPTS, DOCKER_BOOL_OPTS, COMPOSE_VALUE_OPTS, COMPOSE_BOOL_OPTS, DOCKER_DENIED, COMPOSE_DENIED, valueForms };
