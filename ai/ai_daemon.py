#!/usr/bin/env python3
"""
ArxOS AI Integration Daemon

A production-grade Python 3 daemon providing a local LLM integration layer for ArxOS.
Listens on a Unix domain socket and handles queries to local AI backends (Ollama, llama.cpp).

Author: Abhinav Kumar
License: GNU General Public License v3.0 (GPLv3)
"""

import argparse
import asyncio
import configparser
import json
import logging
import os
import signal
import sys
import time
import urllib.request
import uuid
import urllib.error
from logging.handlers import RotatingFileHandler
from typing import Any, Dict, Optional

# --- Configuration & Defaults ---

DEFAULT_CONFIG = {
    'daemon': {
        'socket_path': '/run/arxos/ai-daemon.sock',
        'pid_file': '/run/arxos/ai-daemon.pid',
        'log_file': '/var/log/arxos/ai-daemon.log',
        'max_connections': '8',
        'backend': 'llamacpp',
        'nice_level': '0',
        'oom_score_adj': '0'
    },
    'ollama': {
        'host': '127.0.0.1',
        'port': '11434',
        'model': 'llama2',
        'timeout': '180'
    },
    'llamacpp': {
        'host': '127.0.0.1',
        'port': '8080',
        'timeout': '180'
    }
}

logger = logging.getLogger('ai_daemon')


# --- Backend Adapters ---

class BaseBackend:
    async def generate(self, prompt: str, context: str, max_tokens: int) -> Dict[str, Any]:
        raise NotImplementedError

    async def health(self) -> Dict[str, Any]:
        raise NotImplementedError


class MockBackend(BaseBackend):
    def __init__(self, config: configparser.SectionProxy) -> None:
        self.config = config

    async def generate(self, prompt: str, context: str, max_tokens: int) -> Dict[str, Any]:
        await asyncio.sleep(0.5)
        text = f"Mock response to: {prompt}\nContext provided: {bool(context)}\nTokens requested: {max_tokens}"
        return {
            "text": text,
            "tokens_used": len(text.split()),
            "latency_ms": 500
        }

    async def health(self) -> Dict[str, Any]:
        return {"status": "ok", "message": "Mock backend is running"}


class OllamaBackend(BaseBackend):
    def __init__(self, config: configparser.SectionProxy) -> None:
        self.host = config.get('host', '127.0.0.1')
        self.port = config.get('port', '11434')
        self.model = config.get('model', 'llama2')
        self.timeout = config.getfloat('timeout', 30.0)
        self.url = f"http://{self.host}:{self.port}/api/generate"

    async def _post(self, data: Dict[str, Any]) -> Dict[str, Any]:
        loop = asyncio.get_running_loop()
        req = urllib.request.Request(
            self.url,
            data=json.dumps(data).encode('utf-8'),
            headers={'Content-Type': 'application/json'}
        )
        
        def do_request() -> Dict[str, Any]:
            with urllib.request.urlopen(req, timeout=self.timeout) as response:
                return json.loads(response.read().decode('utf-8'))
        
        return await loop.run_in_executor(None, do_request)

    async def generate(self, prompt: str, context: str, max_tokens: int) -> Dict[str, Any]:
        start_time = time.time()
        full_prompt = f"{context}\n\n{prompt}" if context else prompt
        data = {
            "model": self.model,
            "prompt": full_prompt,
            "stream": False,
            "options": {
                "num_predict": max_tokens
            }
        }
        try:
            resp = await self._post(data)
            latency_ms = int((time.time() - start_time) * 1000)
            return {
                "text": resp.get("response", ""),
                "tokens_used": resp.get("eval_count", 0),
                "latency_ms": latency_ms
            }
        except Exception as e:
            logger.error(f"Ollama backend error: {e}")
            raise RuntimeError(f"Ollama generation failed: {e}")

    async def health(self) -> Dict[str, Any]:
        try:
            loop = asyncio.get_running_loop()
            req = urllib.request.Request(f"http://{self.host}:{self.port}/")
            def do_check():
                with urllib.request.urlopen(req, timeout=5) as response:
                    return response.getcode() == 200
            is_ok = await loop.run_in_executor(None, do_check)
            return {"status": "ok" if is_ok else "error", "message": "Ollama is reachable"}
        except Exception as e:
            return {"status": "error", "message": str(e)}


class LlamaCppBackend(BaseBackend):
    def __init__(self, config: configparser.SectionProxy) -> None:
        self.host = config.get('host', '127.0.0.1')
        self.port = config.get('port', '8080')
        self.timeout = config.getfloat('timeout', 30.0)
        self.url = f"http://{self.host}:{self.port}/v1/chat/completions"

    async def _post(self, data: Dict[str, Any]) -> Dict[str, Any]:
        loop = asyncio.get_running_loop()
        req = urllib.request.Request(
            self.url,
            data=json.dumps(data).encode('utf-8'),
            headers={'Content-Type': 'application/json'}
        )
        
        def do_request() -> Dict[str, Any]:
            with urllib.request.urlopen(req, timeout=self.timeout) as response:
                return json.loads(response.read().decode('utf-8'))
        
        return await loop.run_in_executor(None, do_request)

    async def generate(self, prompt: str, context: str, max_tokens: int) -> Dict[str, Any]:
        start_time = time.time()
        system_message = "You are ArxOS AI, a helpful assistant running locally on the user's computer. Be clear, accurate, and concise."
        if context:
            system_message += f"\n\nAdditional context:\n{context}"
        data = {
            "model": "arxos-local",
            "messages": [
                {"role": "system", "content": system_message},
                {"role": "user", "content": prompt}
            ],
            "max_tokens": max_tokens,
            "stream": False
        }
        try:
            resp = await self._post(data)
            latency_ms = int((time.time() - start_time) * 1000)
            choices = resp.get("choices", [])
            text = choices[0].get("message", {}).get("content", "") if choices else ""
            return {
                "text": text,
                "tokens_used": resp.get("usage", {}).get("completion_tokens", 0),
                "latency_ms": latency_ms
            }
        except Exception as e:
            logger.error(f"LlamaCpp backend error: {e}")
            raise RuntimeError(f"LlamaCpp generation failed: {e}")

    async def health(self) -> Dict[str, Any]:
        try:
            loop = asyncio.get_running_loop()
            req = urllib.request.Request(f"http://{self.host}:{self.port}/health")
            def do_check():
                with urllib.request.urlopen(req, timeout=5) as response:
                    return response.getcode() == 200
            is_ok = await loop.run_in_executor(None, do_check)
            return {"status": "ok" if is_ok else "error", "message": "llama.cpp is reachable"}
        except Exception as e:
            return {"status": "error", "message": str(e)}


# --- Daemon Core ---

class AIDaemon:
    def __init__(self, config: configparser.ConfigParser) -> None:
        self.config = config
        self.socket_path = self.config['daemon']['socket_path']
        self.max_connections = self.config['daemon'].getint('max_connections')
        self.backend_name = os.environ.get('ARXOS_AI_BACKEND', self.config['daemon']['backend'])
        
        self.server: Optional[asyncio.AbstractServer] = None
        self.backend = self._init_backend()
        self.uptime_start = time.time()
        
        self.stats = {
            "query_count": 0,
            "error_count": 0,
            "total_latency_ms": 0
        }
        
        self.semaphore = asyncio.Semaphore(self.max_connections)

    def _init_backend(self) -> BaseBackend:
        if self.backend_name == 'ollama':
            return OllamaBackend(self.config['ollama'])
        elif self.backend_name == 'llamacpp':
            return LlamaCppBackend(self.config['llamacpp'])
        else:
            return MockBackend(self.config['daemon'])

    async def handle_client(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        client_addr = writer.get_extra_info('peername')
        logger.debug(f"Client connected: {client_addr}")
        
        try:
            async with self.semaphore:
                data = await asyncio.wait_for(reader.readline(), timeout=30.0)
                if not data:
                    return
                
                req_str = data.decode('utf-8').strip()
                try:
                    req_obj = json.loads(req_str)
                except json.JSONDecodeError:
                    raise ValueError("Invalid JSON payload")
                
                resp_obj = await self.process_request(req_obj)
                
                writer.write((json.dumps(resp_obj) + '\n').encode('utf-8'))
                await writer.drain()
        
        except asyncio.TimeoutError:
            logger.warning("Connection timeout")
        except Exception as e:
            logger.error(f"Error handling client: {e}")
        finally:
            writer.close()
            await writer.wait_closed()
            logger.debug("Client disconnected")

    async def process_request(self, req: Dict[str, Any]) -> Dict[str, Any]:
        req_id = req.get("id", str(uuid.uuid4()))
        method = req.get("method")
        params = req.get("params", {})
        
        try:
            if method == "health":
                backend_health = await self.backend.health()
                return {
                    "id": req_id,
                    "status": "ok",
                    "result": {
                        "uptime_seconds": int(time.time() - self.uptime_start),
                        "backend_status": backend_health
                    }
                }
            elif method == "stats":
                avg_lat = 0
                if self.stats["query_count"] > 0:
                    avg_lat = self.stats["total_latency_ms"] // self.stats["query_count"]
                return {
                    "id": req_id,
                    "status": "ok",
                    "result": {
                        "query_count": self.stats["query_count"],
                        "error_count": self.stats["error_count"],
                        "avg_latency_ms": avg_lat
                    }
                }
            elif method == "query":
                self.stats["query_count"] += 1
                prompt = params.get("prompt", "")
                context = params.get("context", "")
                max_tokens = params.get("max_tokens", 512)
                
                result = await self.backend.generate(prompt, context, max_tokens)
                self.stats["total_latency_ms"] += result.get("latency_ms", 0)
                
                return {
                    "id": req_id,
                    "status": "ok",
                    "result": result
                }
            else:
                raise ValueError(f"Unknown method: {method}")
                
        except Exception as e:
            self.stats["error_count"] += 1
            logger.exception("Request processing failed")
            return {
                "id": req_id,
                "status": "error",
                "error": {
                    "code": 500,
                    "message": str(e)
                }
            }

    async def start(self) -> None:
        if os.path.exists(self.socket_path):
            os.remove(self.socket_path)
            
        os.makedirs(os.path.dirname(self.socket_path), exist_ok=True)
        self.server = await asyncio.start_unix_server(
            self.handle_client,
            path=self.socket_path
        )
        os.chmod(self.socket_path, 0o666)
        logger.info(f"AI Daemon listening on {self.socket_path} with backend '{self.backend_name}'")
        
        async with self.server:
            await self.server.serve_forever()

    def reload_config(self, config: configparser.ConfigParser) -> None:
        logger.info("Reloading configuration...")
        self.config = config
        self.backend = self._init_backend()
        logger.info(f"Switched to backend: {self.backend_name}")


# --- Resource Management ---

def apply_resource_limits(config: configparser.ConfigParser) -> None:
    try:
        nice_level = config['daemon'].getint('nice_level')
        os.nice(nice_level)
    except Exception as e:
        logger.warning(f"Failed to set nice level: {e}")
        
    try:
        oom_score = config['daemon'].get('oom_score_adj')
        with open('/proc/self/oom_score_adj', 'w') as f:
            f.write(oom_score)
    except Exception as e:
        logger.debug(f"Failed to set oom_score_adj (may need root): {e}")


# --- Main Entry Point ---

def main() -> None:
    parser = argparse.ArgumentParser(description="ArxOS AI Daemon")
    parser.add_argument("--config", type=str, default="/etc/arxos/ai-daemon.conf", help="Path to config file")
    parser.add_argument("--socket", type=str, help="Override socket path")
    parser.add_argument("--backend", type=str, help="Override backend selection")
    parser.add_argument("--foreground", action="store_true", help="Do not daemonize")
    parser.add_argument("--log-level", type=str, choices=["DEBUG", "INFO", "WARNING", "ERROR"], default="INFO")
    args = parser.parse_args()

    # Load config
    config = configparser.ConfigParser()
    config.read_dict(DEFAULT_CONFIG)
    if os.path.exists(args.config):
        config.read(args.config)
        
    if args.socket:
        config['daemon']['socket_path'] = args.socket
    if args.backend:
        config['daemon']['backend'] = args.backend

    # Setup Logging
    log_level = getattr(logging, args.log_level)
    log_file = config['daemon']['log_file']
    log_formatter = logging.Formatter('%(asctime)s - %(name)s - %(levelname)s - %(message)s')
    
    logger.setLevel(log_level)
    
    if args.foreground:
        ch = logging.StreamHandler(sys.stdout)
        ch.setFormatter(log_formatter)
        logger.addHandler(ch)
    else:
        try:
            os.makedirs(os.path.dirname(log_file), exist_ok=True)
            fh = RotatingFileHandler(log_file, maxBytes=10*1024*1024, backupCount=5)
            fh.setFormatter(log_formatter)
            logger.addHandler(fh)
        except PermissionError:
            ch = logging.StreamHandler(sys.stdout)
            ch.setFormatter(log_formatter)
            logger.addHandler(ch)
            logger.warning(f"No permission to write to {log_file}, logging to stdout")

    # Daemonize
    if not args.foreground:
        try:
            pid = os.fork()
            if pid > 0:
                sys.exit(0)
        except OSError as e:
            logger.error(f"Fork failed: {e}")
            sys.exit(1)
            
        os.setsid()
        
        try:
            pid = os.fork()
            if pid > 0:
                sys.exit(0)
        except OSError as e:
            logger.error(f"Fork failed: {e}")
            sys.exit(1)

        sys.stdout.flush()
        sys.stderr.flush()
        devnull = os.open(os.devnull, os.O_RDWR)
        os.dup2(devnull, sys.stdin.fileno())
        os.dup2(devnull, sys.stdout.fileno())
        os.dup2(devnull, sys.stderr.fileno())

    # Write PID file
    pid_file = config['daemon']['pid_file']
    try:
        os.makedirs(os.path.dirname(pid_file), exist_ok=True)
        with open(pid_file, 'w') as f:
            f.write(str(os.getpid()))
    except Exception as e:
        logger.warning(f"Could not write PID file: {e}")

    apply_resource_limits(config)

    daemon = AIDaemon(config)
    loop = asyncio.new_event_loop()
    asyncio.set_event_loop(loop)

    def shutdown_handler(sig: signal.Signals, frame: Any) -> None:
        logger.info(f"Received signal {sig.name}, shutting down...")
        if os.path.exists(pid_file):
            try:
                os.remove(pid_file)
            except OSError:
                pass
        if os.path.exists(daemon.socket_path):
            try:
                os.remove(daemon.socket_path)
            except OSError:
                pass
        sys.exit(0)

    def reload_handler(sig: signal.Signals, frame: Any) -> None:
        logger.info("Received SIGHUP, attempting config reload...")
        new_config = configparser.ConfigParser()
        new_config.read_dict(DEFAULT_CONFIG)
        if os.path.exists(args.config):
            new_config.read(args.config)
        daemon.reload_config(new_config)

    signal.signal(signal.SIGINT, shutdown_handler)
    signal.signal(signal.SIGTERM, shutdown_handler)
    signal.signal(signal.SIGHUP, reload_handler)

    try:
        loop.run_until_complete(daemon.start())
    except Exception as e:
        logger.critical(f"Daemon crashed: {e}")
    finally:
        loop.close()

if __name__ == '__main__':
    main()
