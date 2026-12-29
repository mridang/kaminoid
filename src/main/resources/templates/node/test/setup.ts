import * as fs from 'node:fs';

const config = JSON.parse(fs.readFileSync('/tmp/chasm-config.json', 'utf8'));
process.env.API_BASE_URL = config.baseUrl;
process.env.CHASM_HTTP_URL = config.chasmHttpUrl;
process.env.CHASM_HTTPS_URL = config.chasmHttpsUrl;
process.env.CHASM_INTERNAL_HTTP_URL = config.chasmInternalHttpUrl;
process.env.CHASM_INTERNAL_HTTPS_URL = config.chasmInternalHttpsUrl;
process.env.PROXY_URL = config.proxyUrl;
process.env.PROXY_AUTH_HOST_PORT = config.proxyAuthHostPort;
process.env.HTTP2_URL = config.http2Url;
process.env.HTTP1_TLS_URL = config.http1TlsUrl;
process.env.HTTP2_PLAIN_URL = config.http2PlainUrl;
process.env.HTTP2_INTERNAL_URL = config.http2InternalUrl;
process.env.CA_CERT_PATH = config.caCertPath;
