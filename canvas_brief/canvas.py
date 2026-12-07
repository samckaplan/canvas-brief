from __future__ import annotations

import json
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, Iterator, List, Optional, Tuple

USER_AGENT = "canvas-brief/0.1 (local personal study planner)"


class CanvasError(Exception):
    def __init__(self, status: int, message: str, url: str = "") -> None:
        super().__init__("HTTP {}: {}".format(status, message))
        self.status = status
        self.message = message
        self.url = url


class Canvas:
    """Minimal read-only client for the Canvas LMS REST API.

    Security note: Canvas personal access tokens inherit the full permissions of
    the account that created them. There is no read-only scope. So the read-only
    guarantee lives here: ``_request`` refuses anything that is not a GET. No
    code path in this project can submit an assignment, post a discussion reply,
    delete a file or change a grade, even by accident.
    """

    ALLOWED_METHODS = ("GET",)

    def __init__(
        self,
        base_url: str,
        token: str,
        timeout: int = 30,
        verbose: bool = False,
        max_pages: int = 60,
    ) -> None:
        if not base_url:
            raise CanvasError(0, "No Canvas base URL configured.")
        if not token:
            raise CanvasError(0, "No Canvas token found (Keychain service 'canvas-token').")
        self.base_url = base_url.rstrip("/")
        self._token = token
        self.timeout = timeout
        self.verbose = verbose
        self.max_pages = max_pages
        self.rate_remaining: Optional[int] = None

    # ------------------------------------------------------------------ core

    def _log(self, message: str) -> None:
        if self.verbose:
            print("[canvas] " + message)

    def _request(
        self, path: str, params: Optional[Dict[str, Any]] = None
    ) -> Tuple[Any, Dict[str, str]]:
        url = self.base_url + path
        if params:
            clean = {k: v for k, v in params.items() if v is not None}
            query = urllib.parse.urlencode(clean, doseq=True)
            if query:
                url = url + "?" + query

        method = "GET"
        if method not in self.ALLOWED_METHODS:
            raise CanvasError(0, "Refused non-GET request to Canvas (read-only client).", url)

        last_error: Optional[Exception] = None
        for attempt in range(4):
            request = urllib.request.Request(url, method=method)
            request.add_header("Authorization", "Bearer " + self._token)
            request.add_header("Accept", "application/json")
            request.add_header("User-Agent", USER_AGENT)
            try:
                with urllib.request.urlopen(request, timeout=self.timeout) as response:
                    headers = {k.lower(): v for k, v in response.getheaders()}
                    body = response.read()
                    self._note_rate(headers)
                    if not body:
                        return None, headers
                    try:
                        return json.loads(body.decode("utf-8")), headers
                    except ValueError:
                        raise CanvasError(
                            200, "Canvas returned something that is not JSON.", url
                        )
            except urllib.error.HTTPError as exc:
                headers = {k.lower(): v for k, v in (exc.headers.items() if exc.headers else [])}
                detail = ""
                try:
                    payload = json.loads(exc.read().decode("utf-8"))
                    detail = str(payload.get("message") or payload.get("errors") or "")
                except Exception:
                    detail = ""
                if exc.code == 429 or exc.code >= 500:
                    last_error = CanvasError(exc.code, detail or "transient error", url)
                    wait = _retry_after(headers, attempt)
                    self._log("retrying in {:.1f}s after HTTP {}".format(wait, exc.code))
                    time.sleep(wait)
                    continue
                if exc.code == 401:
                    raise CanvasError(
                        401,
                        "Token rejected. It may have expired (30-day maximum) or been "
                        "revoked. Generate a new one in Canvas > Account > Settings.",
                        url,
                    )
                if exc.code == 403:
                    raise CanvasError(
                        403,
                        "Canvas refused this request. Your school may restrict API "
                        "access for students, or this endpoint may be disabled.",
                        url,
                    )
                raise CanvasError(exc.code, detail or str(exc.reason), url)
            except urllib.error.URLError as exc:
                last_error = CanvasError(0, "network error: {}".format(exc.reason), url)
                time.sleep(_retry_after({}, attempt))
                continue
        raise CanvasError(0, "request failed after retries: {}".format(last_error), url)

    def _note_rate(self, headers: Dict[str, str]) -> None:
        remaining = headers.get("x-rate-limit-remaining")
        if remaining is not None:
            try:
                self.rate_remaining = int(remaining)
            except ValueError:
                self.rate_remaining = None

    def _paginate(self, path: str, params: Optional[Dict[str, Any]] = None) -> Iterator[Any]:
        """Follow Canvas' Link-header pagination. Canvas caps pages at 100 items.

        Retries a page on 429/5xx with the same backoff as ``_request``: a long
        sync is many pages, and one transient hiccup should not lose the rest.
        """
        page_params: Dict[str, Any] = dict(params or {})
        page_params.setdefault("per_page", "100")
        url = self.base_url + path
        if page_params:
            url = url + "?" + urllib.parse.urlencode(
                {k: v for k, v in page_params.items() if v is not None}, doseq=True
            )

        pages = 0
        while url and pages < self.max_pages:
            pages += 1
            raw = None
            headers: Dict[str, str] = {}
            for attempt in range(4):
                request = urllib.request.Request(url, method="GET")
                request.add_header("Authorization", "Bearer " + self._token)
                request.add_header("Accept", "application/json")
                request.add_header("User-Agent", USER_AGENT)
                try:
                    with urllib.request.urlopen(request, timeout=self.timeout) as response:
                        headers = {k.lower(): v for k, v in response.getheaders()}
                        raw = response.read()
                    break
                except urllib.error.HTTPError as exc:
                    page_headers = {
                        k.lower(): v for k, v in (exc.headers.items() if exc.headers else [])
                    }
                    if exc.code == 429 or exc.code >= 500:
                        wait = _retry_after(page_headers, attempt)
                        self._log("retrying page in {:.1f}s after HTTP {}".format(wait, exc.code))
                        time.sleep(wait)
                        continue
                    raise CanvasError(exc.code, str(exc.reason), url)
                except urllib.error.URLError as exc:
                    time.sleep(_retry_after({}, attempt))
                    if attempt == 3:
                        raise CanvasError(0, "network error: {}".format(exc.reason), url)
                    continue
            if raw is None:
                raise CanvasError(0, "page failed after retries", url)

            self._note_rate(headers)
            if not raw:
                return
            data = json.loads(raw.decode("utf-8"))
            if isinstance(data, dict) and "items" in data:
                for item in data["items"]:
                    yield item
            elif isinstance(data, list):
                for item in data:
                    yield item
            else:
                yield data
                return
            url = _next_link(headers.get("link", ""))
            if url:
                time.sleep(0.1)  # be a polite client

    # -------------------------------------------------------------- endpoints

    def self_user(self) -> Dict[str, Any]:
        data, _ = self._request("/api/v1/users/self")
        return data if isinstance(data, dict) else {}

    def courses(self) -> List[Dict[str, Any]]:
        """Active courses with grades if the school allows it."""
        try:
            return list(
                self._paginate(
                    "/api/v1/courses",
                    {
                        "enrollment_state": "active",
                        "include[]": ["total_scores", "current_grading_period_scores", "term"],
                        "state[]": ["available"],
                    },
                )
            )
        except CanvasError as exc:
            if exc.status != 403:
                raise
            # Some schools block grade includes; fall back to the bare list.
            return list(
                self._paginate("/api/v1/courses", {"enrollment_state": "active"})
            )

    def planner_items(self, start_date: str, end_date: str) -> List[Dict[str, Any]]:
        """The best single endpoint: assignments, quizzes, calendar events and
        personal to-dos in one dated feed. Usually requires no extra permissions."""
        return list(
            self._paginate(
                "/api/v1/planner/items",
                {"start_date": start_date, "end_date": end_date},
            )
        )

    def todo(self) -> List[Dict[str, Any]]:
        return list(self._paginate("/api/v1/users/self/todo"))

    def missing_submissions(self) -> List[Dict[str, Any]]:
        return list(self._paginate("/api/v1/users/self/missing_submissions"))

    def upcoming_events(self) -> List[Dict[str, Any]]:
        return list(self._paginate("/api/v1/users/self/upcoming_events"))

    def assignments(self, course_id: Any) -> List[Dict[str, Any]]:
        return list(
            self._paginate(
                "/api/v1/courses/{}/assignments".format(course_id),
                {"include[]": ["submission", "all_dates"], "order_by": "due_at"},
            )
        )


# --------------------------------------------------------------------- helpers


def _next_link(link_header: str) -> Optional[str]:
    """Extract the rel="next" URL from a Link header."""
    if not link_header:
        return None
    for part in link_header.split(","):
        segments = part.split(";")
        if len(segments) < 2:
            continue
        url = segments[0].strip().strip("<>")
        for attr in segments[1:]:
            if 'rel="next"' in attr.replace(" ", ""):
                return url
    return None


def _retry_after(headers: Dict[str, str], attempt: int) -> float:
    value = headers.get("retry-after")
    if value:
        try:
            return min(30.0, float(value))
        except ValueError:
            pass
    return min(8.0, 0.75 * (2 ** attempt))
