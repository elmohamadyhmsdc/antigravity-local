"""Shared FIFO GPU job coordinator for VideoJobs and StudioJobs."""

from __future__ import annotations

import threading
from typing import List, Optional


class GpuCoordinator:
    """Thread-safe FIFO ticket queue ensuring at most one GPU job runs at a time."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._waiting: List[str] = []
        self._active: Optional[str] = None

    def enqueue(self, job_id: str) -> int:
        with self._lock:
            if self._active == job_id:
                return 0
            if job_id not in self._waiting:
                self._waiting.append(job_id)
            return self._waiting.index(job_id)

    def cancel(self, job_id: str) -> None:
        with self._lock:
            if job_id in self._waiting:
                self._waiting.remove(job_id)

    def position(self, job_id: str) -> int:
        with self._lock:
            if job_id in self._waiting:
                return self._waiting.index(job_id)
            return -1

    def is_head(self, job_id: str) -> bool:
        with self._lock:
            return self._active is None and bool(self._waiting) and self._waiting[0] == job_id

    def acquire_head(self, job_id: str) -> bool:
        with self._lock:
            if self._active is not None or not self._waiting or self._waiting[0] != job_id:
                return False
            self._waiting.pop(0)
            self._active = job_id
            return True

    def release(self, job_id: str) -> None:
        with self._lock:
            if self._active == job_id:
                self._active = None
            if job_id in self._waiting:
                self._waiting.remove(job_id)

    def requeue_front(self, job_id: str) -> int:
        """Release active ownership and return `job_id` to the front of the waiting queue."""
        with self._lock:
            if self._active == job_id:
                self._active = None
            if job_id in self._waiting:
                self._waiting.remove(job_id)
            self._waiting.insert(0, job_id)
            return 0

    def has_ticket(self, job_id: str) -> bool:
        with self._lock:
            return self._active == job_id or job_id in self._waiting
