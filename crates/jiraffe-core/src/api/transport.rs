use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;

use crate::error::JiraffeError;

#[derive(Debug, Clone)]
pub struct HttpRequest {
    pub method: String,
    pub url: String,
    pub headers: HashMap<String, String>,
    pub body: Option<Vec<u8>>,
}

#[derive(Debug, Clone)]
pub struct HttpResponse {
    pub status: u16,
    pub body: Vec<u8>,
}

#[async_trait]
pub trait HttpTransport: Send + Sync {
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, JiraffeError>;
}

/// Shared non-blocking Reqwest HTTP/2 transport with rustls (no OpenSSL system dependency).
#[derive(Clone)]
pub struct ReqwestTransport {
    client: reqwest::Client,
}

impl ReqwestTransport {
    pub fn new() -> Result<Self, JiraffeError> {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(30))
            .pool_max_idle_per_host(6)
            .build()
            .map_err(|e| JiraffeError::NetworkError {
                service: "HTTP".to_string(),
                detail: e.to_string(),
            })?;
        Ok(Self { client })
    }
}

#[async_trait]
impl HttpTransport for ReqwestTransport {
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, JiraffeError> {
        let method = reqwest::Method::from_bytes(request.method.as_bytes()).map_err(|e| {
            JiraffeError::InvalidConfiguration {
                message: format!("Invalid HTTP method {}: {e}", request.method),
            }
        })?;
        let mut builder = self.client.request(method, &request.url);
        for (k, v) in &request.headers {
            builder = builder.header(k.as_str(), v.as_str());
        }
        if let Some(body) = request.body {
            builder = builder.body(body);
        }

        let resp = builder.send().await.map_err(|e| JiraffeError::NetworkError {
            service: "HTTP".to_string(),
            detail: e.to_string(),
        })?;
        let status = resp.status().as_u16();
        let bytes = resp.bytes().await.map_err(|e| JiraffeError::NetworkError {
            service: "HTTP".to_string(),
            detail: e.to_string(),
        })?;
        Ok(HttpResponse {
            status,
            body: bytes.to_vec(),
        })
    }
}

/// Closure-backed mock transport for deterministic unit tests.
pub struct MockTransport {
    handler: Arc<dyn Fn(HttpRequest) -> Result<(u16, String), JiraffeError> + Send + Sync>,
}

impl MockTransport {
    pub fn new<F>(f: F) -> Self
    where
        F: Fn(HttpRequest) -> Result<(u16, String), JiraffeError> + Send + Sync + 'static,
    {
        Self {
            handler: Arc::new(f),
        }
    }
}

#[async_trait]
impl HttpTransport for MockTransport {
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, JiraffeError> {
        let (status, body) = (self.handler)(request)?;
        Ok(HttpResponse {
            status,
            body: body.into_bytes(),
        })
    }
}
