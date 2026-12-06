"""Pure decision logic. No I/O, so it is easy to test and to reuse behind any gateway adapter."""
from dataclasses import dataclass, field
from fnmatch import fnmatchcase
from typing import Dict, Optional


@dataclass
class Request:
    # Verified caller login. Set by `tailscale serve` (Tailscale-User-Login header); absent when the
    # request did not come through serve. Phase 2 adds worker identity (task token + VM address).
    login: Optional[str]
    alias: str
    repo: Optional[str] = None
    task_class: Optional[str] = None


@dataclass
class Decision:
    allow: bool
    reason: str = ""
    tags: Dict[str, str] = field(default_factory=dict)

    def to_dict(self) -> Dict:
        return {"allow": self.allow, "reason": self.reason, "tags": self.tags}


class Policy:
    def __init__(self, inventory: Dict, node: str):
        self.node = node
        self.profiles = inventory.get("profiles", {})
        self.members: Dict[str, str] = {}
        self.teams = inventory.get("teams", {})
        for team_name, team in self.teams.items():
            for login in team.get("members", []):
                self.members[login.lower()] = team_name
        self.active_aliases = {
            alias
            for m in inventory.get("models", {}).values()
            if m.get("status") == "active" and m.get("node") == node
            for alias in m.get("aliases", [])
        }

    def member(self, login: Optional[str]) -> Decision:
        """Team membership only: the gateway's first check on every model route, including those its
        pre-call hook does not cover (model listing, token counting)."""
        if not login:
            return Decision(False, "no verified identity (request did not arrive via tailscale serve)")
        team_name = self.members.get(login.lower())
        if team_name is None:
            return Decision(False, f"{login} is not a member of any team")
        return Decision(True, tags={"user": login.lower(), "team": team_name})

    def decide(self, req: Request) -> Decision:
        if not req.login:
            return Decision(False, "no verified identity (request did not arrive via tailscale serve)")
        team_name = self.members.get(req.login.lower())
        if team_name is None:
            return Decision(False, f"{req.login} is not a member of any team")
        team = self.teams[team_name]
        profile_name = team.get("profile", "")
        profile = self.profiles.get(profile_name)
        if profile is None:
            return Decision(False, f"team {team_name} has unknown profile {profile_name}")
        if not any(fnmatchcase(req.alias, p) for p in profile.get("allowed_aliases", [])):
            return Decision(False, f"model alias '{req.alias}' not allowed for profile {profile_name}")
        if req.alias not in self.active_aliases:
            return Decision(False, f"model alias '{req.alias}' is not served on {self.node}")

        tags = {
            "user": req.login.lower(),
            "team": team_name,
            "tier": str(team.get("tier", "")),
            "profile": profile_name,
            "node": self.node,
            "model_alias": req.alias,
        }
        if req.repo:
            tags["repo"] = req.repo
        if req.task_class:
            tags["task_class"] = req.task_class
        # TODO: per-user concurrency (profile.max_concurrent_requests_per_user)
        return Decision(True, "", tags)
