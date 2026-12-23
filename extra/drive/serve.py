import http.server, socketserver
class S(socketserver.ThreadingTCPServer): allow_reuse_address = True
S(('127.0.0.1', 8123), http.server.SimpleHTTPRequestHandler).serve_forever()
