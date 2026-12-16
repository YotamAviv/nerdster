/**
 * The home statement: an identity key's own word on which server has its statements.
 *
 *   { statement: 'net.one-of-us.home', time, I, home: { url }, signature }
 *
 * It's always the first in the key's stream, and permanent. A stream without one is from before they
 * existed, and its home is ONE-OF-US.NET. See hablotengo/doc/security_holes.md, S1.
 *
 * Shared file: keep identical across nerdster, oneofus, hablotengo.
 */

const HOME_TYPE = 'net.one-of-us.home';

/** Why this server must not store this statement, or null. myExportUrl: undefined, except on identity servers. */
function homeProblem(statement, streamName, myExportUrl) {
  if (statement.statement !== HOME_TYPE) return null;
  if (!myExportUrl) return 'this server is not a home for identity keys';
  if (streamName !== 'statements') return 'a home statement belongs in the statements stream';
  if (statement.previous != null) return 'a home statement must be the first statement';
  const url = statement.home?.url;
  if (url !== myExportUrl()) return `home is ${url}, but this is ${myExportUrl()}`;
  return null;
}

module.exports = { HOME_TYPE, homeProblem };
