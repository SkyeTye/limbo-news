"""Step 7 rules: no code passages, short researchable questions, topics."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ.update(DATA_DIR=tempfile.mkdtemp(), ANTHROPIC_API_KEY="test")
from backend.factcheck import research as r

def test_code():
    assert r.looks_like_code('{"query":{"bool":{"must":[{"match_phrase":{"doc_text":"Brenenson"}}]}')
    assert r.looks_like_code('<div class="x">Hello there friend</div>')
    assert not r.looks_like_code("The city sent a letter to Flock Safety on September 23 ending the contract.")
    assert not r.looks_like_code('The mayor said "we are done with this vendor" at the meeting.')

def test_questions():
    assert r.ask_problems(["Ask your council member whether they plan to renew it?"])
    assert r.ask_problems(["Did the city council vote on the Flock contract in a public meeting last year or not at all?"])
    assert not r.ask_problems(["Did the city council vote to end the Flock contract?"])

def test_topic():
    assert r.guess_topic("Standing up to the Flock cameras") == "Policing and safety"
    assert r.guess_topic("asdf") == "Other"
    assert "Other" in r.TOPICS

if __name__ == "__main__":
    for k, f in list(globals().items()):
        if k.startswith("test_"):
            f(); print("ok", k)
