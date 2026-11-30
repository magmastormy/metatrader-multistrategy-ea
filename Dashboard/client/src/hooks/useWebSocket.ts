import { useState, useEffect, useRef, useCallback } from 'react';
import type { WSMessage } from '../types/ea-state';

export type ConnectionStatus = 'connecting' | 'connected' | 'disconnected' | 'reconnecting' | 'error';

interface UseWebSocketReturn {
  lastMessage: WSMessage | null;
  isConnected: boolean;
  status: ConnectionStatus;
  reconnect: () => void;
}

export function useWebSocket(onMessage?: (msg: WSMessage) => void): UseWebSocketReturn {
  const [lastMessage, setLastMessage] = useState<WSMessage | null>(null);
  const [status, setStatus] = useState<ConnectionStatus>('connecting');
  const wsRef = useRef<WebSocket | null>(null);
  const reconnectTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const reconnectDelayRef = useRef(1000);
  const maxReconnectDelay = 30000;
  const reconnectAttemptsRef = useRef(0);
  const maxReconnectAttempts = 10;
  const urlRef = useRef<string>('');
  const onMessageRef = useRef(onMessage);
  useEffect(() => {
    onMessageRef.current = onMessage;
  }, [onMessage]);

  const buildUrl = useCallback(() => {
    const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
    return `${protocol}//${window.location.hostname}:8765/ws`;
  }, []);

  const buildProtocols = useCallback(() => {
    const token = import.meta.env.VITE_EA_DASHBOARD_TOKEN as string | undefined;
    if (!token) return ['dashboard'];
    const bytes = new TextEncoder().encode(token);
    let binary = '';
    bytes.forEach((byte) => { binary += String.fromCharCode(byte); });
    const encoded = btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    return ['dashboard', `token.${encoded}`];
  }, []);

  const connectRef = useRef<() => void>(() => {});
  const setIsConnectedState = useCallback((connected: boolean) => {
    setStatus(connected ? 'connected' : 'disconnected');
  }, []);

  const connect = useCallback(() => {
    const wsUrl = buildUrl();
    urlRef.current = wsUrl;

    if (wsRef.current?.readyState === WebSocket.OPEN || wsRef.current?.readyState === WebSocket.CONNECTING) {
      return;
    }

    setStatus('connecting');
    const ws = new WebSocket(wsUrl, buildProtocols());
    wsRef.current = ws;

    ws.onopen = () => {
      setIsConnectedState(true);
      reconnectDelayRef.current = 1000;
      reconnectAttemptsRef.current = 0;
    };

    ws.onmessage = (event) => {
      try {
        const msg: WSMessage = JSON.parse(event.data);
        setLastMessage(msg);
        onMessageRef.current?.(msg);
      } catch {
        const fallback: WSMessage = { type: 'log', data: { raw: event.data } };
        setLastMessage(fallback);
        onMessageRef.current?.(fallback);
      }
    };

    ws.onclose = (event) => {
      setIsConnectedState(false);
      wsRef.current = null;

      if (event.wasClean) {
        setStatus('disconnected');
      } else {
        setStatus('reconnecting');
        const delay = reconnectDelayRef.current;
        reconnectTimeoutRef.current = setTimeout(() => {
          reconnectDelayRef.current = Math.min(delay * 2, maxReconnectDelay);
          reconnectAttemptsRef.current += 1;
          if (reconnectAttemptsRef.current >= maxReconnectAttempts) {
            setStatus('error');
            return;
          }
          connectRef.current();
        }, delay);
      }
    };

    ws.onerror = () => {
      setStatus('error');
      ws.close();
    };
  }, [buildUrl, buildProtocols, setIsConnectedState]);

  useEffect(() => {
    connectRef.current = connect;
    connect();
    return () => {
      if (reconnectTimeoutRef.current) clearTimeout(reconnectTimeoutRef.current);
      if (wsRef.current) {
        wsRef.current.onclose = null;
        wsRef.current.close();
      }
    };
  }, [connect]);

  const reconnect = useCallback(() => {
    reconnectDelayRef.current = 1000;
    reconnectAttemptsRef.current = 0;
    if (wsRef.current) {
      wsRef.current.onclose = null;
      wsRef.current.close();
    }
    connectRef.current();
  }, []);

  return { lastMessage, isConnected: status === 'connected', status, reconnect };
}
