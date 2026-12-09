"""Test scripts/lab.sh with fake terraform, aws and curl commands. Nothing contacts AWS."""
import os
import pty
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FAKES = {
    "terraform": """#!/bin/sh
echo "terraform $*" >> "$LOG"
case "$1 $2" in
  "state list") [ -f "$STATE" ] || exit 1; cat "$STATE" ;;
  "console ") read -r q; [ "$q" = var.aws_region ] && echo '"us-west-2"' || echo '"ucertify-ws22"' ;;
  "output -raw") [ "$3" = region ] && printf '%s' "${REGION-us-east-1}" && exit 0; [ "$3" = power_state ] && printf '%s' "${POWER:-running}" && exit 0; printf '%s' "$SITE_URL"; [ -n "$SITE_URL" ] ;;
  "apply -input=false") [ -z "$FAIL_APPLY" ] || exit 1; [ -n "$KEEP_STATE" ] || : > "$STATE"; [ -z "$BREAK_STATE" ] || mv "$STATE" "$STATE.broken" ;;
esac
""",
    "aws": """#!/bin/sh
echo "aws $*" >> "$LOG"
case "$1 $2" in
  "sts get-caller-identity") [ -z "$SIGNED_OUT" ] || exit 1; echo 123456789012 ;;
  "ec2 describe-instances") printf '%s' "$LEFTOVER" ;;
  "s3api head-bucket") [ -z "$MISSING_BUCKET" ] || exit 1 ;;
  "s3api get-bucket-versioning") echo Enabled ;;
  "s3api list-objects-v2") if [ -n "$REMOTE_STATE_KEY" ]; then echo "$REMOTE_STATE_KEY"; else echo None; fi ;;
esac
""",
    "curl": "#!/bin/sh\necho \"curl $*\" >> \"$LOG\"\nprintf '%s' \"${HEALTH-ok}\"\n",
    "sleep": "#!/bin/sh\necho \"sleep $*\" >> \"$LOG\"\n",
}


class LabScript(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        for name, text in FAKES.items():
            path = self.dir / name
            path.write_text(text)
            path.chmod(0o755)
        self.log, self.state = self.dir / "log", self.dir / "state"
        # Run a copy, so the tests never use a real lab's state file.
        self.project = self.dir / "project"
        (self.project / "scripts").mkdir(parents=True)
        self.script = self.project / "scripts/lab.sh"
        shutil.copy(ROOT / "scripts/lab.sh", self.script)
        self.log.touch()

    def run_lab(self, *args, answer=None, **env):
        env = {**os.environ, "PATH": f"{self.dir}:{os.environ['PATH']}", "LOG": str(self.log), "STATE": str(self.state),
               "SITE_URL": "", **env}
        command = [str(self.script), *args]
        if answer is None:
            r = subprocess.run(command, env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False, timeout=30)
            return r.returncode, r.stdout + r.stderr
        # The script accepts an answer only from a terminal, so use a test one.
        master, slave = pty.openpty()
        os.write(master, (answer + "\n").encode())
        try:
            r = subprocess.run(command, env=env, stdin=slave, capture_output=True, text=True, check=False, timeout=30)
        finally:
            os.close(slave)
            os.close(master)
        return r.returncode, r.stdout + r.stderr

    def calls(self):
        return self.log.read_text()

    def lab_exists(self):
        self.state.write_text("data.aws_partition.current\naws_vpc.lab\n")

    @staticmethod
    def _create_local_state(path, arn):
        path.write_text(
            '{"resources":[{"instances":[{"attributes":{"arn":"'
            + arn
            + '"}}]}]}'
        )

    def test_rejects_unknown_commands(self):
        for args in ((), ("delete",), ("build", "--yes")):
            self.assertEqual(self.run_lab(*args)[0], 2)
        self.assertEqual(self.calls(), "")

    def test_needs_aws_sign_in_and_hides_the_account(self):
        self.assertEqual(self.run_lab("build", SIGNED_OUT="1")[0], 1)
        self.assertNotIn("terraform", self.calls())
        self.assertNotIn("123456789012", self.run_lab("plan")[1])

    def test_state_init_needs_a_person_to_confirm_before_changing_s3(self):
        code, out = self.run_lab("state-init")
        self.assertEqual(code, 1)
        self.assertIn("run this in a terminal", out)
        self.assertNotIn("s3api", self.calls())
        self.assertNotIn("terraform", self.calls())

    def test_state_init_secures_bucket_and_initializes_separate_states(self):
        code, out = self.run_lab("state-init", answer="state-init", MISSING_BUCKET="1")
        self.assertEqual(code, 0, out)
        calls = self.calls()
        self.assertIn("s3api create-bucket --region us-east-1 --bucket shasta-ws22-state-123456789012-us-east-1", calls)
        self.assertIn("s3api put-public-access-block", calls)
        self.assertIn("s3api put-bucket-ownership-controls", calls)
        self.assertIn("s3api put-bucket-encryption", calls)
        self.assertIn("s3api put-bucket-versioning", calls)
        self.assertIn("aws:SecureTransport", calls)
        self.assertIn("terraform init -input=false -backend-config=bucket=shasta-ws22-state-123456789012-us-east-1", calls)
        self.assertIn("-backend-config=key=terraform/lab/terraform.tfstate", calls)
        self.assertIn("-backend-config=key=terraform/lab-data/terraform.tfstate", calls)
        self.assertIn("terraform -chdir=data init", calls)
        self.assertIn("Keep the local state backup", out)

    def test_state_init_reconfigures_existing_remote_state_without_overwriting(self):
        remote_key = "terraform/lab/terraform.tfstate"
        code, out = self.run_lab(
            "state-init", answer="state-init", REMOTE_STATE_KEY=remote_key
        )
        self.assertEqual(code, 0, out)
        calls = self.calls()
        self.assertIn("Using existing remote state at " + remote_key, out)
        self.assertIn("-backend-config=key=" + remote_key + " -reconfigure", calls)
        self.assertNotIn("-backend-config=key=" + remote_key + " -migrate-state", calls)

    def test_state_init_rejects_state_from_another_account(self):
        self._create_local_state(
            self.project / "terraform.tfstate",
            "arn:aws:ec2:us-east-1:999999999999:instance/i-1234567890abcdef0",
        )
        code, out = self.run_lab("state-init", answer="state-init")
        self.assertEqual(code, 1)
        self.assertIn("another AWS account", out)
        self.assertNotIn("s3api", self.calls())
        self.assertNotIn("terraform", self.calls())

    def test_plan_never_applies(self):
        self.assertEqual(self.run_lab("plan")[0], 0)
        self.assertNotIn("apply", self.calls())

    def test_build_and_destroy_need_the_exact_word_from_a_person(self):
        self.lab_exists()
        for command in ("build", "destroy"):
            self.assertEqual(self.run_lab(command)[0], 1)
            for answer in ("", "yes", command.upper()):
                code, out = self.run_lab(command, answer=answer)
                self.assertEqual(code, 1)
                self.assertIn("Nothing changed", out)
        self.assertNotIn("apply", self.calls())

    def test_build_applies_only_the_reviewed_plan(self):
        code, out = self.run_lab("build", answer="build", SITE_URL="https://example.cloudfront.net")
        self.assertEqual(code, 0, out)
        self.assertIn("The site works", out)
        lines = [x for x in self.calls().splitlines() if " plan " in x or " apply " in x]
        self.assertEqual(len(lines), 2)
        plan = re.fullmatch(r"terraform plan -input=false -out=(lab-\d+\.tfplan)", lines[0]).group(1)
        self.assertEqual(lines[1], f"terraform apply -input=false {plan}")
        self.assertIn("https://example.cloudfront.net/?health=1", self.calls())

    def test_database_has_its_own_state_and_no_delete_command(self):
        self.assertEqual(self.run_lab("data-destroy")[0], 2)
        self.assertEqual(self.run_lab("data-build", answer="build")[0], 1)
        self.assertNotIn("apply", self.calls())
        (self.project / "terraform.tfvars").touch()
        self.assertEqual(self.run_lab("data-build", answer="data-build")[0], 0)
        calls = [x for x in self.calls().splitlines() if x.startswith("terraform")]
        self.assertTrue(calls and all(x.startswith("terraform -chdir=data ") for x in calls), calls)
        self.assertIn("-var-file=../terraform.tfvars", self.calls())
        self.assertNotIn("-destroy", self.calls())

    def test_destroy_never_uses_the_database_folder(self):
        self.lab_exists()
        code, out = self.run_lab("destroy", answer="destroy")
        self.assertEqual(code, 0, out)
        self.assertNotIn("-chdir=data", self.calls())
        self.assertIn("keeps the separate database", out)

    def test_build_fails_if_the_site_never_works(self):
        code, out = self.run_lab("build", answer="build", SITE_URL="https://example.cloudfront.net", HEALTH="error")
        self.assertEqual(code, 1)
        self.assertNotIn("The site works", out)
        # 60 tries, each with up to 10 seconds for curl and a 20-second wait, is at most 30 minutes.
        calls = self.calls().splitlines()
        self.assertEqual(sum(x.startswith("curl") and "--max-time 10" in x for x in calls), 60)
        self.assertEqual(calls.count("sleep 20"), 60)

    def test_plan_files_are_removed(self):
        real = (self.dir / "terraform").read_text()
        (self.dir / "terraform").write_text(real.replace(
            'case "$1 $2" in', 'for a; do case "$a" in -out=*) : > "${a#-out=}" ;; esac; done\ncase "$1 $2" in', 1))
        self.assertEqual(self.run_lab("build", answer="no")[0], 1)
        self.assertEqual(self.run_lab("build", answer="build")[0], 0)
        self.assertEqual(list(self.project.rglob("*.tfplan")), [])

    def test_labs_without_a_saved_region_use_the_setting(self):
        self.lab_exists()
        for command, answer in (("status", None), ("destroy", "destroy")):
            code, out = self.run_lab(command, answer=answer, REGION="")
            self.assertEqual(code, 0, out)
        self.assertIn("aws ec2 describe-instances --region us-west-2", self.calls())
        self.assertNotIn("aws ec2 describe-instances --region us-east-1", self.calls())

    def test_checks_only_this_labs_names(self):
        self.lab_exists()
        self.run_lab("status")
        self.run_lab("destroy", answer="destroy")
        checks = [x for x in self.calls().splitlines() if x.startswith("aws ec2")]
        self.assertEqual(len(checks), 4)
        for check in checks:
            self.assertIn("Name=tag:Name,Values=ucertify-ws22-", check)
            self.assertNotIn("*", check)

    def test_stopped_site_is_not_checked(self):
        code, out = self.run_lab("build", answer="build", SITE_URL="https://example.cloudfront.net", POWER="stopped")
        self.assertEqual(code, 0, out)
        self.assertNotIn("curl", self.calls())

    def test_destroy_does_nothing_without_a_lab(self):
        for text in (None, "", "data.aws_partition.current\n"):
            if text is not None:
                self.state.write_text(text)
            code, out = self.run_lab("destroy", REGION="")
            self.assertEqual(code, 0, out)
            self.assertIn("None found", out)
            # An earlier destroy may have stopped before it checked AWS.
            code, out = self.run_lab("destroy", REGION="", LEFTOVER="i-123")
            self.assertEqual(code, 1)
            self.assertIn("i-123", out)
        self.assertNotIn("terraform plan", self.calls())
        self.assertNotIn("apply", self.calls())

    def test_unreadable_state_is_an_error_not_an_empty_lab(self):
        (self.project / "terraform.tfstate").write_text("damaged")
        for command in ("status", "destroy"):
            code, out = self.run_lab(command)
            self.assertEqual(code, 1)
            self.assertIn("may still be running", out)
        self.assertNotIn("apply", self.calls())

    def test_destroy_uses_the_reviewed_plan_and_checks_aws(self):
        self.lab_exists()
        code, out = self.run_lab("destroy", answer="destroy")
        self.assertEqual(code, 0, out)
        self.assertIn("None found", out)
        self.assertRegex(self.calls(), r"plan -destroy -input=false -out=(lab-\d+\.tfplan)\nterraform apply -input=false \1\n")
        self.assertIn("aws ec2 describe-vpcs --region us-east-1", self.calls())
        self.assertNotIn("auto-approve", self.calls())

    def test_destroy_reports_failures_and_anything_left_behind(self):
        for env in ({"FAIL_APPLY": "1"}, {"KEEP_STATE": "1"}, {"BREAK_STATE": "1"}, {"LEFTOVER": "i-123"}):
            self.lab_exists()
            code, out = self.run_lab("destroy", answer="destroy", **env)
            self.assertNotEqual(code, 0, env)
            self.assertNotIn("None found", out)


if __name__ == "__main__":
    unittest.main()
