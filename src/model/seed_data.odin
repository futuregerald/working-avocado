package model

Demo_Prep_Seed :: struct {
	kind:       Prep_Kind,
	prompt:     string,
	hint:       string,
	user_notes: string,
	done:       bool,
}

Demo_Note_Seed :: struct {
	body:       string,
	created_at: string,
	ai_learn:   bool,
}

Demo_Offer_Seed :: struct {
	has_offer:    bool,
	base_salary:  i64,
	annual_bonus: i64,
	sign_on:      i64,
	equity:       string,
	deadline:     string,
	benefits:     string,
	notes:        string,
}

Demo_Vault_Seed :: struct {
	kind:       Vault_Kind,
	title:      string,
	category:   string,
	meta:       string,
	file_path:  string,
	content:    string,
	created_at: string,
	ai_learn:   bool,
}

Demo_Role_Seed :: struct {
	slug:                     string,
	company:                  string,
	title:                    string,
	comp_display:             string,
	pay_max_k:                int,
	location:                 string,
	work_mode:                Work_Mode,
	fit_score:                int,
	fit_tier:                 Fit_Tier,
	age_label:                string,
	age_days:                 int,
	stage:                    Stage,
	stage_note:               string,
	source:                   string,
	org_note:                 string,
	apply_url:                string,
	why_fits:                 string,
	vibe_source:              string,
	vibe_text:                string,
	stretch_note:             string,
	full_jd_mandate:          string,
	full_jd_responsibilities: string,
	full_jd_requirements:     string,
	full_jd_benefits:         string,
	cover_letter:             string,
	letter_saved:             bool,
	feedback:                 Feedback_Kind,
	is_new:                   bool,
	prep:                     []Demo_Prep_Seed,
	notes:                    []Demo_Note_Seed,
	offer:                    Demo_Offer_Seed,
	vault:                    []Demo_Vault_Seed,
}

Demo_Profile_Seed :: struct {
	slug:         string,
	display_name: string,
	first_name:   string,
	email:        string,
	monogram:     string,
	subtitle:     string,
	resume_label: string,
	resume_mode:  Resume_Mode,
	resume_file:  string,
	resume_text:  string,
	roles:        []Demo_Role_Seed,
}

@(private="file")
DEVON_NORTHSTAR_PREP := [5]Demo_Prep_Seed{
	{kind = .Question, prompt = "Walk through an incident where silent failures eroded customer trust and how you redesigned recovery.", hint = "Anchor on observability blind spots, ownership incentives, and measurable drop in recovery time."},
	{kind = .Question, prompt = "How do you sequence platform re-architecture while keeping product velocity steady?", hint = "Use your GraphQL and pull-request platform rebuild as an incremental rollout story."},
	{kind = .Question, prompt = "Design a multi-tenant sandbox orchestration tier.", hint = "Cover cold-start latency budgets, isolation boundaries, and noisy-neighbor throttling."},
	{kind = .Improvement, prompt = "Quantify compute cost and p99 latency deltas on page 1 of your resume."},
	{kind = .Improvement, prompt = "Add one bullet highlighting multi-region SLA ownership and failover drills."},
}

@(private="file")
DEVON_NORTHSTAR_NOTES := [1]Demo_Note_Seed{
	{body = "Spotted two former Staff engineers from my network working on their scheduler team. Ask in the intro call how RFC sign-off works across time zones.", created_at = "Yesterday · 4:15 PM", ai_learn = false},
}

@(private="file")
DEVON_VELA_PREP := [3]Demo_Prep_Seed{
	{kind = .Question, prompt = "What are the first three signals you look for in a developer platform during your first 60 days?", hint = "Build times, flaky test rate, and qualitative friction interviews with product squads.", user_notes = "Mentioned build-time telemetry and shadowing 4 product PRs in week 2 - resonated strongly."},
	{kind = .Improvement, prompt = "Confirm equity strike price, latest valuation, and exercise window before signing.", done = true},
	{kind = .Improvement, prompt = "Clarify sign-on bonus flexibility in writing before Friday deadline.", done = false},
}

@(private="file")
DEVON_VELA_NOTES := [2]Demo_Note_Seed{
	{body = "VP Eng felt genuinely calm and direct with zero performative urgency. Team retention is 94% over the last two years.", created_at = "2 days ago · 2:40 PM", ai_learn = false},
	{body = "Personal reminder: check whether the Friday deadline can slide to Monday so I can finish my Northstar intro cleanly.", created_at = "Yesterday · 6:05 PM", ai_learn = false},
}

@(private="file")
DEVON_VELA_VAULT := [2]Demo_Vault_Seed{
	{
		kind       = .File,
		title      = "Vela_Systems_Offer_Letter.pdf",
		category   = "Offer letter",
		meta       = "PDF · 184 KB",
		file_path  = "~/Documents/Vela_Systems_Offer_Letter.pdf",
		content    = "VELA SYSTEMS INC. - FORMAL OFFER SUMMARY (LOCAL COPY)\nRole: Director of Engineering, Developer Platform (100% Remote US)\nBase Salary: $295,000 annually\nTarget Bonus: $30,000 paid semi-annually\nEquity Grant: 0.18% (4-year vest, 1-year cliff, 10-year exercise window)\nStart Date: Flexible",
		created_at = "2 days ago",
		ai_learn   = false,
	},
	{
		kind       = .Text,
		title      = "Recruiter Comp & Equity Breakdown",
		category   = "Recruiter email",
		meta       = "Pasted text · 410 chars",
		content    = "Hi Devon - echoing our call: base is firm at $295k, target bonus is $30k (historically paid at 100%), and equity is 0.18% at our Series B preferred valuation (~$110k/yr annualized). If a $25k sign-on helps bridge your current vest, let me know by Thursday.",
		created_at = "Yesterday",
		ai_learn   = false,
	},
}

@(private="file")
DEVON_KESTREL_PREP := [3]Demo_Prep_Seed{
	{kind = .Question, prompt = "How do you translate engineering reliability investments into clear board updates?", hint = "Tie error budgets and incident costs to customer retention and enterprise deal velocity."},
	{kind = .Question, prompt = "How do you keep a 24-person engineering org close to customers without adding layers?", hint = "Show rotating customer pairings and crisp written RFC ownership."},
	{kind = .Improvement, prompt = "Draft two concise examples of executive roadmap trade-offs led with Product."},
}

@(private="file")
DEVON_BRIAR_PREP := [2]Demo_Prep_Seed{
	{kind = .Question, prompt = "Tell us about scaling an AI-assisted code quality workflow without slowing senior reviewers.", hint = "Explain signal-to-noise gating and keeping humans in control of final approvals."},
	{kind = .Improvement, prompt = "Summarize your Go and TypeScript telemetry platform benchmarks into 3 bullet points."},
}

@(private="file")
DEVON_HARBOR_PREP := [3]Demo_Prep_Seed{
	{kind = .Question, prompt = "How do you balance on-call health with roadmap commitments?", hint = "Cite explicit error-budget policies and quarterly toil-burn sprints."},
	{kind = .Question, prompt = "Describe a database partitioning migration with zero downtime.", hint = "Walk through dual-writes, shadow reads, backfill verification, and rollback gates."},
	{kind = .Improvement, prompt = "Prepare a 3-minute architecture narrative on query decoupling and zero-downtime migrations."},
}

@(private="file")
DEVON_SOLSTICE_PREP := [2]Demo_Prep_Seed{
	{kind = .Question, prompt = "How do you ramp quickly into an unfamiliar analytical query domain while leading Staff engineers?", hint = "Focus on pairing with Staff ICs, reading query plans first-hand, and anchoring on customer latency goals."},
	{kind = .Improvement, prompt = "Bridge your Postgres partitioning experience explicitly to analytical workload bottlenecks."},
}

@(private="file")
DEVON_ROLES := [6]Demo_Role_Seed{
	{
		slug                     = "northstar",
		company                  = "Northstar Cloud",
		title                    = "Director of Engineering, Runtime Platform",
		comp_display             = "$310k-$365k + Equity",
		pay_max_k                = 365,
		location                 = "100% Remote (US)",
		work_mode                = .Remote,
		fit_score                = 94,
		fit_tier                 = .Solid_Fit,
		age_label                = "2d ago",
		age_days                 = 2,
		stage                    = .Up_Next,
		source                   = "Engineering Blog",
		apply_url                = "https://jobs.ashbyhq.com/northstar-cloud/runtime-platform-director",
		why_fits                 = "Multi-team developer runtime and internal platform leadership matching your 20+ engineer scale.",
		vibe_source              = "Northstar Eng Blog - Durable Workflows post",
		vibe_text                = "Written-first async RFC culture building developer-first compute with pragmatic AI guardrails.",
		full_jd_mandate          = "Northstar Cloud powers deterministic workflow runtimes for 14,000+ engineering teams. You will lead three platform squads (24 engineers across Go, Rust, and TypeScript) responsible for sandbox isolation, scheduling latency, and developer experience.",
		full_jd_responsibilities = "- Partner directly with the CTO and Principal Engineers on multi-region durability architecture and quarterly reliability goals.\n- Coach three Engineering Managers and Staff ICs while keeping RFC reviews lightweight and unblocked.\n- Own capacity economics, p99 cold-start budgets, and transparent customer incident postmortems.",
		full_jd_requirements     = "- 10+ years in software engineering with 5+ years managing managers or multi-squad platform groups.\n- Production fluency with Go or TypeScript distributed systems, Postgres at scale, and Kubernetes.\n- Track record of shipping internal developer platforms without halting product delivery.",
		full_jd_benefits         = "$310,000-$365,000 base salary, meaningful Series C equity, 100% family health coverage, $3,000 home office setup, 5 weeks paid vacation, and async-friendly US hours.",
		cover_letter             = "Hi Northstar Runtime team,\n\nReading your Durable Workflows write-up resonated immediately - especially the trade-offs around deterministic recovery without forcing developers into heavyweight orchestration frameworks.\n\nOver the past decade I have led multi-team platform and AI enablement organizations of 20+ engineers, rebuilding core pull-request and GraphQL infrastructure while keeping deployment velocity steady across Go, TypeScript, and Kubernetes.\n\nI would welcome a concise conversation about how you are scaling the runtime platform group over the next four quarters.\n\nBest,\nDevon Park",
		letter_saved             = true,
		prep                     = DEVON_NORTHSTAR_PREP[:],
		notes                    = DEVON_NORTHSTAR_NOTES[:],
	},
	{
		slug                     = "vela",
		company                  = "Vela Systems",
		title                    = "Director of Engineering, Developer Platform",
		comp_display             = "$295k + $30k Bonus + 0.18%",
		pay_max_k                = 325,
		location                 = "100% Remote (US)",
		work_mode                = .Remote,
		fit_score                = 93,
		fit_tier                 = .Solid_Fit,
		age_label                = "3d ago",
		age_days                 = 3,
		stage                    = .Offer,
		stage_note               = "Offer letter received - decision due Friday, May 15",
		source                   = "Founder Referral",
		apply_url                = "https://jobs.ashbyhq.com/vela-systems/director-dev-platform",
		why_fits                 = "Directly matches your multi-squad developer platform, build pipeline, and AI enablement background with warm executive alignment.",
		vibe_source              = "Final Panel & VP Eng Chat",
		vibe_text                = "Low-ego, written-first product engineering team; transparent roadmap and sustainable remote hours across US East and Central.",
		full_jd_mandate          = "Vela Systems builds secure cloud workspaces for mid-market engineering teams. As Director of Developer Platform, you will lead 18 engineers across CI/CD, internal SDKs, and AI-assisted code quality tooling.",
		full_jd_responsibilities = "- Shape the 12-month developer productivity roadmap alongside Product and Security leadership.\n- Grow two Engineering Managers and mentor senior engineers moving into Staff roles.\n- Maintain sub-3-minute CI pipelines and clear engineering quality standards across 90 engineers.",
		full_jd_requirements     = "- Proven history leading multi-team developer platform or infrastructure organizations.\n- Hands-on comfort reviewing Go, TypeScript, and PostgreSQL system designs.\n- Calm, written-first communication style in a distributed US team.",
		full_jd_benefits         = "$295,000 base + $30,000 target annual bonus + 0.18% equity (4-year vest), 100% family health coverage, 4% 401k match, $2,500 workspace stipend, 5 weeks PTO.",
		cover_letter             = "Hi Vela Systems team,\n\nIt was great speaking with your platform leads about keeping developer tooling fast and humane as the org grows past 90 engineers.\n\nMy background leading 20+ engineers across pull-request infrastructure, GraphQL platforms, and pragmatic AI review tools aligns closely with what Vela needs over the next year.\n\nBest,\nDevon Park",
		letter_saved             = true,
		feedback                 = .Like,
		prep                     = DEVON_VELA_PREP[:],
		notes                    = DEVON_VELA_NOTES[:],
		offer                    = Demo_Offer_Seed{
			has_offer    = true,
			base_salary  = 295000,
			annual_bonus = 30000,
			sign_on      = 25000,
			equity       = "0.18% options (~$110k/yr est., 10-yr exercise window)",
			deadline     = "Friday, May 15",
			benefits     = "100% medical/dental/vision, 4% 401k match, $2,500 home office, 5 weeks PTO + winter week off",
			notes        = "Recruiter signaled $20k-$25k sign-on bonus flexibility if we align on a June start date.",
		},
		vault = DEVON_VELA_VAULT[:],
	},
	{
		slug                     = "kestrel",
		company                  = "Kestrel Labs",
		title                    = "VP of Engineering",
		comp_display             = "Est. $275k-$320k",
		pay_max_k                = 320,
		location                 = "100% Remote (US East)",
		work_mode                = .Remote,
		fit_score                = 91,
		fit_tier                 = .Solid_Fit,
		age_label                = "4d ago",
		age_days                 = 4,
		stage                    = .Up_Next,
		source                   = "Careers Page",
		org_note                 = "68 people / 24 eng (Series B)",
		apply_url                = "https://kestrellabs.example/careers/vp-engineering",
		why_fits                 = "Small-org VP scope right at your proven 20+ engineer scale with direct CEO and Product partnership.",
		vibe_source              = "Founder Handbook & Security Postmortems",
		vibe_text                = "Transparent security engineering culture, zero middle-management theater, hands-on architectural leaders.",
		stretch_note             = "First formal VP title reporting directly to CEO and quarterly board updates.",
		full_jd_mandate          = "Kestrel Labs builds developer-friendly secrets and compliance automation. Reporting to the CEO, you will lead our 24-person engineering team through our next phase of enterprise growth.",
		full_jd_responsibilities = "- Own engineering hiring, leveling, and technical architecture across Core Platform, Security, and App squads.\n- Partner with the Head of Product on crisp upfront scoping so squads ship without churn.\n- Represent engineering clearly in quarterly board reviews and enterprise customer conversations.",
		full_jd_requirements     = "- Experience leading 15-35 engineers in a high-trust B2B software or developer-tools company.\n- Strong systems instincts across cloud security, Go/TypeScript, and relational data stores.\n- Comfort staying pragmatic and close to technical trade-offs.",
		full_jd_benefits         = "Estimated $275k-$320k base + meaningful VP equity, Remote US East preferred, comprehensive healthcare, $2,000 learning stipend.",
		cover_letter             = "Hi Kestrel founders,\n\nYour public security postmortems and flat technical leadership ethos stood out immediately.\n\nI have led 20+ engineer platform organizations directly alongside founders and product leaders, balancing architecture durability with steady delivery.\n\nBest,\nDevon Park",
		letter_saved             = true,
		prep                     = DEVON_KESTREL_PREP[:],
	},
	{
		slug                     = "briar",
		company                  = "Briar Compute",
		title                    = "Senior Engineering Manager, Core Systems",
		comp_display             = "$270k-$305k + Equity",
		pay_max_k                = 305,
		location                 = "Hybrid (Boston · 2d/wk)",
		work_mode                = .Hybrid,
		fit_score                = 88,
		fit_tier                 = .Solid_Fit,
		age_label                = "5d ago",
		age_days                 = 5,
		stage                    = .Applied,
		stage_note               = "Application submitted 3 days ago",
		source                   = "Greenhouse",
		apply_url                = "https://boards.greenhouse.io/briarcompute/jobs/sem-core-systems",
		why_fits                 = "High-craft systems leadership across Go telemetry, build caches, and developer productivity.",
		vibe_source              = "Engineering Architecture Notes",
		vibe_text                = "Focused engineering teams with small scopes, written design docs, and low meeting load.",
		full_jd_mandate          = "Lead two Core Systems squads (14 engineers) delivering distributed build caching and telemetry pipelines.",
		full_jd_responsibilities = "- Guide technical design reviews across Go and TypeScript services.\n- Mentor Senior and Staff engineers while protecting deep focus time.",
		full_jd_requirements     = "- 8+ years building backend systems with 4+ years managing engineering teams.\n- Strong debugging intuition in production cloud infrastructure.",
		full_jd_benefits         = "$270,000-$305,000 base + equity, 2 days/week hybrid in Boston, 4 weeks PTO.",
		cover_letter             = "Hi Briar Compute team,\n\nBuilding fast, predictable build infrastructure is work I care deeply about. I would enjoy comparing notes on your distributed caching roadmap.\n\nBest,\nDevon Park",
		letter_saved             = true,
		prep                     = DEVON_BRIAR_PREP[:],
	},
	{
		slug                     = "harbor",
		company                  = "Harbor Mesh",
		title                    = "Director of Infrastructure Engineering",
		comp_display             = "$290k-$335k + Equity",
		pay_max_k                = 335,
		location                 = "100% Remote (US)",
		work_mode                = .Remote,
		fit_score                = 90,
		fit_tier                 = .Solid_Fit,
		age_label                = "2d ago",
		age_days                 = 2,
		stage                    = .Interviewing,
		stage_note               = "System architecture conversation scheduled Thursday",
		source                   = "Ashby",
		apply_url                = "https://jobs.ashbyhq.com/harbor-mesh/director-infra",
		why_fits                 = "Deep overlap with Go, Kubernetes, Postgres partitioning, and sustainable on-call practices.",
		vibe_source              = "Reliability Engineering Blog",
		vibe_text                = "Pragmatic reliability culture that prioritizes blameless learning and clean automation.",
		full_jd_mandate          = "Own Harbor Mesh's global cluster failover, Postgres fleet reliability, and internal infrastructure tooling across 18 engineers.",
		full_jd_responsibilities = "- Lead two Infrastructure Engineering Managers and Staff SREs.\n- Partner with Product Engineering to protect on-call health via explicit error budgets.",
		full_jd_requirements     = "- Multi-team infrastructure or reliability leadership experience.\n- Hands-on fluency with Kubernetes, Go, and PostgreSQL operations.",
		full_jd_benefits         = "$290,000-$335,000 base + equity, 100% remote US, 5 weeks PTO, wellness stipend.",
		cover_letter             = "Hi Harbor Mesh team,\n\nYour architecture notes on global cluster failover and low-ego incident reviews reflect how I like to build reliable systems.\n\nWith deep Go, Kubernetes, and Postgres partitioning experience across multi-team orgs, I would enjoy discussing how to protect on-call health while shipping core infrastructure.\n\nBest,\nDevon Park",
		letter_saved             = true,
		prep                     = DEVON_HARBOR_PREP[:],
	},
	{
		slug                     = "solstice",
		company                  = "Solstice Data",
		title                    = "Director of Engineering, Analytics Core",
		comp_display             = "$268k-$310k + Equity",
		pay_max_k                = 310,
		location                 = "100% Remote (US)",
		work_mode                = .Remote,
		fit_score                = 78,
		fit_tier                 = .Stretch,
		age_label                = "6d ago",
		age_days                 = 6,
		stage                    = .Up_Next,
		source                   = "Lever",
		apply_url                = "https://jobs.lever.co/solsticedata/director-analytics-core",
		why_fits                 = "Strong distributed SQL and multi-squad delivery scale with a calm remote handbook.",
		vibe_source              = "Public Engineering Handbook",
		vibe_text                = "Async documentation-first remote org with clear team charters.",
		stretch_note             = "Enterprise BI and columnar query engine vertical domain depth.",
		full_jd_mandate          = "Guide Solstice Data's Analytics Core engineering group (16 engineers) delivering fast SQL federation and customer-facing reporting workloads.",
		full_jd_responsibilities = "- Coordinate query optimization milestones with Staff database engineers and Product.\n- Improve multi-tenant cost predictability and query latency across enterprise accounts.",
		full_jd_requirements     = "- Proven engineering leadership across data-intensive backend systems.\n- Familiarity with analytical query engines, columnar storage, or large-scale SQL tuning.",
		full_jd_benefits         = "$268,000-$310,000 base + equity, 100% remote US, async culture.",
		prep                     = DEVON_SOLSTICE_PREP[:],
	},
}

@(private="file")
MAYA_LINDEN_PREP := [4]Demo_Prep_Seed{
	{kind = .Question, prompt = "Two urgent board requests collide with a founder's deep-work block - how do you resolve it?", hint = "Explain your triage criteria, clarify true deadlines, and present a clean 2-option recommendation."},
	{kind = .Question, prompt = "Walk through how you plan a 60-person company offsite from budget to run-of-show.", hint = "Highlight venue negotiation, dietary/travel tracking, contingency buffers, and debriefs."},
	{kind = .Improvement, prompt = "Put your largest offsite headcount (120 attendees) and budget size in the top 3 bullets."},
	{kind = .Improvement, prompt = "Mention Notion and Slack exec-briefing workflows explicitly on page 1."},
}

@(private="file")
MAYA_LINDEN_NOTES := [1]Demo_Note_Seed{
	{body = "Loved how respectful the job post is about hours - they explicitly mention no weekend chat expectations unless an offsite is live.", created_at = "Today · 9:20 AM", ai_learn = false},
}

@(private="file")
MAYA_CAIRN_PREP := [2]Demo_Prep_Seed{
	{kind = .Question, prompt = "How do you keep two executives aligned when their priorities shift mid-week?", hint = "Share your daily 5-minute sync note or shared priority tracker.", user_notes = "Shared the Friday look-ahead doc template - the COO loved it."},
	{kind = .Improvement, prompt = "Confirm July vacation week in the written offer before signing.", done = true},
}

@(private="file")
MAYA_CAIRN_NOTES := [2]Demo_Note_Seed{
	{body = "Both the COO and VP People were genuinely warm and unhurried during the final conversation. Zero red flags on boundaries.", created_at = "Yesterday · 3:10 PM", ai_learn = false},
	{body = "Compare their medical deductible with our current family plan before saying yes on Wednesday.", created_at = "Today · 8:45 AM", ai_learn = false},
}

@(private="file")
MAYA_CAIRN_VAULT := [2]Demo_Vault_Seed{
	{
		kind       = .Text,
		title      = "Offer Summary from COO & People Ops",
		category   = "Recruiter email",
		meta       = "Pasted text · 340 chars",
		content    = "Hi Maya - we are thrilled to offer you the Senior Executive Assistant, Operations role at $114,000 base plus an $8,000 annual bonus (paid in December), 100% Remote US. We also noted your July family trip and will include that pre-approved time off in the final letter.",
		created_at = "Yesterday",
		ai_learn   = false,
	},
	{
		kind       = .File,
		title      = "Cairn_Health_2026_Benefits_Guide.pdf",
		category   = "Benefits summary",
		meta       = "PDF · 412 KB",
		file_path  = "~/Documents/Cairn_Health_2026_Benefits_Guide.pdf",
		content    = "CAIRN HEALTH 2026 BENEFITS OVERVIEW (LOCAL COPY)\nMedical/Dental/Vision: 100% employee / 85% dependents\n401(k): 3% safe-harbor match immediate vest\nWellness & Home Office: $1,500/yr flexible stipend\nTime Off: 4 weeks PTO + 10 holidays + winter closure",
		created_at = "Yesterday",
		ai_learn   = false,
	},
}

@(private="file")
MAYA_MARROW_PREP := [2]Demo_Prep_Seed{
	{kind = .Question, prompt = "How do you manage rapidly shifting international travel across 3 partners?", hint = "Mention backup flight holds, timezone-adjusted itineraries, and mobile-ready dossiers."},
	{kind = .Improvement, prompt = "Add a concrete example of managing last-minute international itinerary changes cleanly.", done = true},
}

@(private="file")
MAYA_ROLES := [3]Demo_Role_Seed{
	{
		slug                     = "linden",
		company                  = "Linden Studio",
		title                    = "Executive Assistant to the CEO & Co-Founders",
		comp_display             = "$105k-$125k + Bonus",
		pay_max_k                = 125,
		location                 = "100% Remote (US East)",
		work_mode                = .Remote,
		fit_score                = 95,
		fit_tier                 = .Solid_Fit,
		age_label                = "1d ago",
		age_days                 = 1,
		stage                    = .Up_Next,
		source                   = "Company Blog",
		apply_url                = "https://jobs.ashbyhq.com/linden-studio/ea-ceo-founders",
		why_fits                 = "Direct C-suite support for a 90-person design-first product company; heavy board prep, quarterly offsites, and founder calendar triage.",
		vibe_source              = "Founder Letter & Team Reviews",
		vibe_text                = "Warm, high-trust culture that treats EA as a true strategic thought partner.",
		full_jd_mandate          = "Partner closely with Linden Studio's CEO and Co-Founder to protect deep creative focus, keep board communications crisp, and run memorable quarterly offsites for our 90-person team.",
		full_jd_responsibilities = "- Manage multi-timezone calendars, inbox triage, and pre-meeting briefs for two co-founders.\n- Coordinate quarterly board packets, investor updates, and confidential executive follow-ups.\n- Plan and execute two company-wide retreats per year (70-100 attendees).",
		full_jd_requirements     = "- 6+ years supporting C-suite executives or founders in design, tech, or creative organizations.\n- Calm judgment under shifting schedules, high discretion, and strong written polish.",
		full_jd_benefits         = "$105,000-$125,000 base + 10% target bonus, 100% Remote US East, full health benefits, $2,000 home office budget, 4 weeks PTO.",
		cover_letter             = "Dear Linden Studio team,\n\nYour founder letter about protecting deep creative focus while growing to 90 people immediately felt familiar - that balance is at the heart of the work I love most.\n\nOver nine years supporting C-suite founders across design-led studios, I have built multi-timezone calendar systems, prepared crisp board packets, and run 80-to-120-person company offsites.\n\nWarmly,\nMaya Lin",
		letter_saved             = true,
		prep                     = MAYA_LINDEN_PREP[:],
		notes                    = MAYA_LINDEN_NOTES[:],
	},
	{
		slug                     = "cairn",
		company                  = "Cairn Health",
		title                    = "Senior Executive Assistant, Operations",
		comp_display             = "$114k + $8k Bonus",
		pay_max_k                = 122,
		location                 = "Remote (US)",
		work_mode                = .Remote,
		fit_score                = 91,
		fit_tier                 = .Solid_Fit,
		age_label                = "3d ago",
		age_days                 = 3,
		stage                    = .Offer,
		stage_note               = "Written offer ready - decision due Wednesday, May 13",
		source                   = "Careers Page",
		apply_url                = "https://cairnhealth.example/careers/senior-ea-ops",
		why_fits                 = "Supporting COO and VP People; strong overlap with cross-timezone scheduling, board packets, and vendor coordination.",
		vibe_source              = "Team Culture Page & Final Chat",
		vibe_text                = "Calm async-friendly operating rhythm, realistic hours, clear boundaries.",
		full_jd_mandate          = "Serve as Senior Executive Assistant to Cairn Health's COO and VP of People, keeping executive schedules, board readiness, and vendor budgets calm and predictable.",
		full_jd_responsibilities = "- Orchestrate cross-timezone calendars and daily priority briefs for two senior leaders.\n- Own board meeting logistics, executive retreat planning, and operations vendor contracts.",
		full_jd_requirements     = "- 7+ years of executive assistant experience supporting VP or C-suite leaders.\n- Track record managing confidential personnel and board communications.",
		full_jd_benefits         = "$114,000 base + $8,000 annual bonus, 100% medical/dental/vision, $1,500 wellness stipend, 4 weeks PTO + winter break.",
		cover_letter             = "Hello Cairn Health Operations team,\n\nSupporting a COO and VP of People works best when calendar orchestration and board preparation run on a quiet, predictable cadence.\n\nWarmly,\nMaya Lin",
		letter_saved             = true,
		feedback                 = .Like,
		prep                     = MAYA_CAIRN_PREP[:],
		notes                    = MAYA_CAIRN_NOTES[:],
		offer                    = Demo_Offer_Seed{
			has_offer    = true,
			base_salary  = 114000,
			annual_bonus = 8000,
			sign_on      = 0,
			equity       = "Cash-focused package (no equity)",
			deadline     = "Wednesday, May 13",
			benefits     = "100% employee health coverage, $1,500 annual wellness stipend, 4 weeks PTO + 1-week winter break",
			notes        = "COO offered pre-approved July family trip week off and flexible 8:30-4:30 Eastern rhythm.",
		},
		vault = MAYA_CAIRN_VAULT[:],
	},
	{
		slug                     = "marrow",
		company                  = "Marrow Ventures",
		title                    = "Executive Assistant, Managing Partners",
		comp_display             = "$110k-$130k + Bonus",
		pay_max_k                = 130,
		location                 = "Hybrid (NYC · 2d/wk)",
		work_mode                = .Hybrid,
		fit_score                = 84,
		fit_tier                 = .Solid_Fit,
		age_label                = "5d ago",
		age_days                 = 5,
		stage                    = .Applied,
		stage_note               = "Applied via Greenhouse",
		source                   = "Greenhouse",
		apply_url                = "https://boards.greenhouse.io/marrowventures/jobs/ea-partners",
		why_fits                 = "High-trust partner support, LP meeting coordination, international travel, and portfolio founder events.",
		vibe_source              = "Partner Posts",
		vibe_text                = "Fast-moving small partnership (18 people), direct ownership, high polish.",
		full_jd_mandate          = "Support three Managing Partners at an 18-person venture firm in NYC (2 days/week hybrid), coordinating international travel, LP meetings, and portfolio founder dinners.",
		full_jd_responsibilities = "- Manage shifting multi-partner travel itineraries and concise 1-page pre-meeting dossiers.\n- Host quarterly LP briefings and intimate 30-person founder gatherings.",
		full_jd_requirements     = "- Experience supporting senior partners or executives with complex travel.\n- Comfortable working 2 days/week in NYC.",
		full_jd_benefits         = "$110,000-$130,000 base + discretionary bonus, commuter benefits, full healthcare.",
		cover_letter             = "Dear Marrow Ventures team,\n\nSupporting managing partners requires anticipation, polish, and total composure when international itineraries shift on short notice.\n\nWarmly,\nMaya Lin",
		letter_saved             = true,
		prep                     = MAYA_MARROW_PREP[:],
	},
}

demo_seed_profiles :: proc() -> [2]Demo_Profile_Seed {
	return [2]Demo_Profile_Seed{
		{
			slug         = "devon",
			display_name = "Devon Park",
			first_name   = "Devon",
			email        = "devon.park@example.com",
			monogram     = "DP",
			subtitle     = "Eng Director · $260k+",
			resume_label = "Devon Park Primary Resume",
			resume_mode  = .File,
			resume_file  = "~/Documents/Devon_Park_Resume.pdf",
			resume_text  = "18+ yrs engineering leader & builder; scaled multi-team developer platform & AI enablement orgs (22 engineers); rebuilt core pull-request & GraphQL platform; shipped org-wide AI review & QA workflows; Go, TypeScript, React, Postgres partitioning, Kubernetes.",
			roles        = DEVON_ROLES[:],
		},
		{
			slug         = "maya",
			display_name = "Maya Lin",
			first_name   = "Maya",
			email        = "maya.lin@example.com",
			monogram     = "ML",
			subtitle     = "Exec Assistant · $95k+",
			resume_label = "Maya Lin Primary Resume",
			resume_mode  = .File,
			resume_file  = "~/Documents/Maya_Lin_EA_Resume.docx",
			resume_text  = "9+ yrs Senior Executive Assistant supporting C-suite founders & VPs across design-led tech and creative studios; complex multi-timezone calendar orchestration, board meeting prep, offsites (40-120 attendees), travel logistics, vendor budgets, and confidential communications.",
			roles        = MAYA_ROLES[:],
		},
	}
}
