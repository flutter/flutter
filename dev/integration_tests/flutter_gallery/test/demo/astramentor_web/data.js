/* ==========================================================================
   AstraMentor AI — Structured Knowledge Datasets (Browser + Node Shared)
   ========================================================================== */

(function (root) {
  const ASTRA_DATA = {
    defaultProfile: {
      name: "Scholar",
      dailyFocusGoalMins: 180,
      customAccent: "",
      theme: "nebula",
      activeView: "overview",
      xp: 340,
      streak: 7,
      focusMinutes: 145,
      unlockedBadges: ["scholar"]
    },

    defaultScheduleSettings: {
      wake: "07:00",
      sleep: "22:30",
      peakStart: "08:30",
      peakEnd: "12:00",
      chronotype: "morning",
      intensity: "balanced",
      breakEveryMins: 60,
      breakLengthMins: 15,
      includeRoutineInPlan: true,
      fixedCommitments: [
        {
          id: "fix_lunch",
          title: "Lunch & Midday Unplug",
          start: "13:00",
          end: "13:45",
          days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"],
          category: "Meal",
          enabled: true
        },
        {
          id: "fix_workout",
          title: "Evening Movement / Walk",
          start: "18:00",
          end: "18:45",
          days: ["Mon", "Wed", "Fri"],
          category: "Health",
          enabled: true
        }
      ]
    },

    subjects: [
      {
        id: "cs-ai",
        name: "Computer Science & AI",
        icon: "💻",
        category: "STEM",
        difficulty: "High Demand · Core Tech",
        overview: "Master algorithms, system design, and modern neural architectures by pairing theory with shipped code.",
        weeklyTargetHours: 10,
        loggedMinutes: 180,
        preferredTime: "morning",
        sessionMins: 75,
        priority: "high",
        color: "#8b5cf6",
        concepts: ["Big-O & Data Structures", "Dynamic Programming", "Linear Algebra for ML", "Transformers & Attention", "Distributed Systems"],
        pitfall: "Watching tutorials passively without writing code from scratch or debugging edge cases.",
        resources: [
          { title: "MIT 6.006 Algorithms", url: "" },
          { title: "Andrej Karpathy Zero-to-Hero", url: "" },
          { title: "Designing Data-Intensive Applications", url: "" }
        ],
        roadmap: [
          { id: "cs1", text: "Trees, Graphs, BFS/DFS & Heap implementation", done: true, estMins: 120 },
          { id: "cs2", text: "Dynamic Programming & Memoization patterns", done: true, estMins: 150 },
          { id: "cs3", text: "Build Backpropagation & Mini-GPT in Python", done: false, estMins: 180 },
          { id: "cs4", text: "System Design: Caching, Sharding & Rate Limiting", done: false, estMins: 120 },
          { id: "cs5", text: "Deploy an end-to-end AI project with evals", done: false, estMins: 240 }
        ],
        flashcards: [
          { id: "fc_cs1", q: "Why does Scaled Dot-Product Attention divide by √d_k?", a: "To prevent dot products from growing too large in magnitude, which would push softmax into regions with tiny gradients." },
          { id: "fc_cs2", q: "What is the average vs worst-case time complexity of Quicksort?", a: "Average: O(n log n); Worst-case: O(n²) when pivot selection consistently splits arrays unevenly." }
        ]
      },
      {
        id: "math",
        name: "Mathematics & Logic",
        icon: "📐",
        category: "STEM",
        difficulty: "Foundational Rigor",
        overview: "Build intuition across calculus, linear algebra, probability, and proof-based reasoning.",
        weeklyTargetHours: 8,
        loggedMinutes: 120,
        preferredTime: "morning",
        sessionMins: 60,
        priority: "high",
        color: "#06b6d4",
        concepts: ["Eigenvalues & SVD", "Multivariable Gradients", "Bayes' Theorem", "Convex Optimization", "Proof by Induction"],
        pitfall: "Memorizing formulas instead of visualizing geometric transformations and derivations.",
        resources: [
          { title: "3Blue1Brown Essence of Linear Algebra", url: "" },
          { title: "Strang's Linear Algebra", url: "" },
          { title: "Blitzstein Stat 110", url: "" }
        ],
        roadmap: [
          { id: "m1", text: "Vector spaces, rank, and matrix transformations", done: true, estMins: 90 },
          { id: "m2", text: "Eigenvalues, eigenvectors & SVD intuition", done: true, estMins: 120 },
          { id: "m3", text: "Partial derivatives, Jacobians & chain rule", done: false, estMins: 90 },
          { id: "m4", text: "Conditional probability, Bayes & distributions", done: false, estMins: 120 }
        ],
        flashcards: [
          { id: "fc_m1", q: "What does the determinant of a 2×2 matrix represent geometrically?", a: "The signed area scaling factor of the linear transformation (0 means space collapses into a lower dimension)." },
          { id: "fc_m2", q: "State Bayes' Theorem cleanly.", a: "P(A|B) = [P(B|A) · P(A)] / P(B)." }
        ]
      },
      {
        id: "biology",
        name: "Medicine & Bio-Sciences",
        icon: "🧬",
        category: "Life Sciences",
        difficulty: "High Recall + Lab Depth",
        overview: "Connect cellular mechanisms, genetics, and physiology using spaced repetition and clinical case synthesis.",
        weeklyTargetHours: 9,
        loggedMinutes: 90,
        preferredTime: "afternoon",
        sessionMins: 50,
        priority: "medium",
        color: "#10b981",
        concepts: ["CRISPR & Gene Expression", "Metabolic Pathways", "Immunology Cascades", "Pharmacokinetics", "Neurotransmission"],
        pitfall: "Relying on rereading textbooks rather than active recall and mechanism drawing.",
        resources: [
          { title: "First Aid & Anki Decks", url: "" },
          { title: "Molecular Biology of the Cell", url: "" },
          { title: "Ninja Nerd Physiology", url: "" }
        ],
        roadmap: [
          { id: "b1", text: "Central Dogma: Transcription & Epigenetic control", done: true, estMins: 90 },
          { id: "b2", text: "Cellular respiration & ATP synthesis pathways", done: false, estMins: 90 },
          { id: "b3", text: "Innate vs Adaptive Immune signaling", done: false, estMins: 120 },
          { id: "b4", text: "Solve 20 integrated clinical case vignettes", done: false, estMins: 150 }
        ],
        flashcards: [
          { id: "fc_b1", q: "Which organelle modifies, sorts, and packages proteins for secretion?", a: "The Golgi apparatus." },
          { id: "fc_b2", q: "What distinguishes competitive vs non-competitive enzyme inhibition?", a: "Competitive binds the active site (raises Km, Vmax unchanged); non-competitive binds an allosteric site (lowers Vmax, Km unchanged)." }
        ]
      },
      {
        id: "physics",
        name: "Physics & Robotics",
        icon: "⚛️",
        category: "STEM",
        difficulty: "First-Principles Modeling",
        overview: "Bridge classical mechanics, electromagnetism, and control theory into real-world hardware and simulations.",
        weeklyTargetHours: 7,
        loggedMinutes: 60,
        preferredTime: "afternoon",
        sessionMins: 60,
        priority: "medium",
        color: "#38bdf8",
        concepts: ["Lagrangian Mechanics", "Maxwell's Equations", "PID & State-Space Control", "Kinematics & Transforms", "Thermodynamics"],
        pitfall: "Plugging numbers too early instead of keeping symbolic variables and checking units.",
        resources: [
          { title: "Feynman Lectures on Physics", url: "" },
          { title: "Steve Brunton Control Bootcamp", url: "" },
          { title: "Modern Robotics (Lynch)", url: "" }
        ],
        roadmap: [
          { id: "p1", text: "Newtonian & Lagrangian energy formulations", done: true, estMins: 90 },
          { id: "p2", text: "Rigid body kinematics & homogeneous matrices", done: false, estMins: 120 },
          { id: "p3", text: "Simulate a PID inverted pendulum controller", done: false, estMins: 150 },
          { id: "p4", text: "Electromagnetism & signal filtering basics", done: false, estMins: 120 }
        ],
        flashcards: [
          { id: "fc_p1", q: "What do the three terms in a PID controller respond to?", a: "Proportional (present error), Integral (accumulated past error), Derivative (predicted future rate of change)." }
        ]
      },
      {
        id: "economics",
        name: "Economics & Strategy",
        icon: "📈",
        category: "Business",
        difficulty: "Decision & Market Modeling",
        overview: "Analyze incentives, macro cycles, valuation, and competitive moats with quantitative clarity.",
        weeklyTargetHours: 6,
        loggedMinutes: 60,
        preferredTime: "evening",
        sessionMins: 45,
        priority: "low",
        color: "#f59e0b",
        concepts: ["Game Theory & Nash Equilibrium", "Discounted Cash Flow", "Macro Monetary Policy", "Unit Economics (LTV/CAC)", "Causal Inference"],
        pitfall: "Confusing correlation in market data with causal mechanisms.",
        resources: [
          { title: "Aswath Damodaran Valuation", url: "" },
          { title: "Thinking Strategically (Dixit)", url: "" },
          { title: "Marginal Revolution University", url: "" }
        ],
        roadmap: [
          { id: "e1", text: "Supply, elasticity & marginal utility models", done: true, estMins: 60 },
          { id: "e2", text: "Read 3 public company 10-K filings & unit economics", done: true, estMins: 90 },
          { id: "e3", text: "Game theory payoff matrices & Nash equilibria", done: false, estMins: 90 },
          { id: "e4", text: "Build a 5-year DCF & sensitivity model", done: false, estMins: 120 }
        ],
        flashcards: [
          { id: "fc_e1", q: "What is a healthy SaaS LTV:CAC benchmark?", a: "Typically 3:1 or higher, with CAC payback under 12 months." }
        ]
      },
      {
        id: "design",
        name: "Product Design & UX",
        icon: "🎨",
        category: "Creative & Law",
        difficulty: "Craft + User Psychology",
        overview: "Craft memorable digital products through typography, motion choreography, accessibility, and user research.",
        weeklyTargetHours: 7,
        loggedMinutes: 75,
        preferredTime: "evening",
        sessionMins: 60,
        priority: "medium",
        color: "#f472b6",
        concepts: ["Visual Hierarchy & Grids", "Design Systems & Tokens", "Interaction Micro-Animations", "WCAG Accessibility", "Jobs-to-be-Done Research"],
        pitfall: "Designing purely for Dribbble aesthetics without solving user friction or edge states.",
        resources: [
          { title: "Refactoring UI", url: "" },
          { title: "Don't Make Me Think", url: "" },
          { title: "Laws of UX", url: "" }
        ],
        roadmap: [
          { id: "d1", text: "Typography pairing, spacing scales & contrast", done: true, estMins: 60 },
          { id: "d2", text: "Component tokens & responsive layout systems", done: true, estMins: 90 },
          { id: "d3", text: "Prototype interactive micro-animations & states", done: false, estMins: 120 },
          { id: "d4", text: "Conduct 5 usability tests & synthesize findings", done: false, estMins: 120 }
        ],
        flashcards: [
          { id: "fc_d1", q: "What is Fitts's Law in UI design?", a: "The time to acquire a target is a function of the distance to and size of the target—make primary actions larger and closer." }
        ]
      }
    ],

    mentors: [
      {
        id: "arya",
        name: "Dr. Arya Vance",
        role: "Principal AI & Systems Mentor",
        avatar: "🤖",
        style: "First-principles, concise, project-driven",
        specialty: "CS, AI Engineering, System Design",
        prompts: [
          "How should I structure my next 14 days to master AI?",
          "Critique my study vs building balance",
          "Give me a portfolio project idea that stands out"
        ],
        playbook: [
          "70% building & debugging, 30% reading theory.",
          "Always write an evaluation benchmark before tweaking a model.",
          "Explain complex systems on one page before coding."
        ],
        greeting: "Welcome! I'm Dr. Arya Vance. Tell me what you're building or studying in CS/AI—let's turn theory into shipped proof."
      },
      {
        id: "julian",
        name: "Prof. Julian Mercer",
        role: "Applied Math & Quant Advisor",
        avatar: "📐",
        style: "Socratic, intuitive, rigorous",
        specialty: "Calculus, Linear Algebra, Quant Reasoning",
        prompts: [
          "How do I stop forgetting math proofs?",
          "Connect Linear Algebra to real careers",
          "Test me with a quick intuition puzzle"
        ],
        playbook: [
          "Derive key equations from memory every Sunday.",
          "Draw the geometry before computing numbers.",
          "Solve 3 hard problems rather than 20 trivial drills."
        ],
        greeting: "Hello scholar. Mathematics isn't memorization—it's pattern compression. Where do you feel stuck right now?"
      },
      {
        id: "elena",
        name: "Dr. Elena Rostova",
        role: "Bio-Sciences & Med Strategist",
        avatar: "🧬",
        style: "Structured, empathetic, evidence-based",
        specialty: "Medicine, Biotech, Neuroscience",
        prompts: [
          "Design a high-retention study loop for Biology",
          "Should I pick Medicine or Computational Bio?",
          "How do I avoid exam burnout?"
        ],
        playbook: [
          "Never read a chapter twice—convert it into 10 recall prompts.",
          "Anchor pathways to clinical symptoms or real experiments.",
          "Protect 7.5+ hours of sleep for memory consolidation."
        ],
        greeting: "Hi there! I'm Dr. Elena Rostova. Whether you're navigating pre-med, biotech, or dense biology chapters, let's optimize your retention."
      },
      {
        id: "marcus",
        name: "Marcus Sterling",
        role: "Venture, Finance & Career Coach",
        avatar: "🧭",
        style: "Sharp, strategic, ROI-focused",
        specialty: "Finance, Startups, Career Positioning",
        prompts: [
          "How do I choose a high-leverage career field?",
          "How to network with mentors authentically?",
          "Evaluate my skills for FinTech vs Product"
        ],
        playbook: [
          "Combine two rare skills (e.g., Biology + ML, Law + AI).",
          "Publish proof-of-work case studies publicly.",
          "Optimize for steep learning curves early in your career."
        ],
        greeting: "Good to connect. I'm Marcus. Let's align your daily study habits with high-leverage market opportunities."
      },
      {
        id: "sora",
        name: "Sora Takahashi",
        role: "Creative Director & HCI Mentor",
        avatar: "✨",
        style: "Visual, human-centered, craft-obsessed",
        specialty: "UX/UI Design, Motion, Creative Tech",
        prompts: [
          "How do I develop an eye for unique interfaces?",
          "Blend coding and design into one career",
          "Review my design learning roadmap"
        ],
        playbook: [
          "Reverse-engineer 1 world-class interface every week.",
          "Motion should clarify spatial intent, never distract.",
          "Talk to 3 real users before polishing pixels."
        ],
        greeting: "Hey creator! I'm Sora. Let's sharpen your visual taste, interaction craft, and design engineering portfolio."
      },
      {
        id: "kai",
        name: "Coach Kai",
        role: "Routine & Peak Performance Coach",
        avatar: "🔥",
        style: "Actionable, habit-science, zero fluff",
        specialty: "Focus Systems, Energy Management, Anti-Procrastination",
        prompts: [
          "Fix my afternoon energy crash",
          "Build a 15-minute anti-procrastination ritual",
          "How many deep-work hours should I aim for?"
        ],
        playbook: [
          "Win the first 45 minutes before checking messages.",
          "Use a 2-minute 'minimum viable start' when resistance hits.",
          "End every day with a 3-line shutdown note for tomorrow."
        ],
        greeting: "Coach Kai here. Motivation fades; well-designed routines win. What's the biggest friction in your daily schedule?"
      }
    ],

    fields: [
      {
        id: "ai-ml",
        name: "AI & Machine Learning Engineering",
        icon: "🧠",
        tags: ["ai", "hardware"],
        traits: { analytical: 90, creative: 55, building: 92, people: 50, theory: 85 },
        demand: "Explosive (Top 1% growth)",
        salaryBand: "$135k – $260k+",
        learningCurve: "Steep Math + Coding",
        dayInLife: "Training & evaluating models, building agentic pipelines, optimizing inference latency, and reading new papers.",
        starterSubjects: ["cs-ai", "math"],
        first90Days: "Master Python + PyTorch, implement transformers from scratch, and ship 2 evaluated AI apps."
      },
      {
        id: "comp-bio",
        name: "Computational Biology & HealthTech",
        icon: "🧬",
        tags: ["bio", "ai"],
        traits: { analytical: 85, creative: 48, building: 75, people: 72, theory: 88 },
        demand: "Very High (Precision Medicine)",
        salaryBand: "$115k – $210k+",
        learningCurve: "Dual-Domain (Bio + Data)",
        dayInLife: "Analyzing genomic sequences, modeling protein folding, and collaborating with wet-lab scientists.",
        starterSubjects: ["biology", "cs-ai"],
        first90Days: "Learn Python data tooling, explore genomic datasets, and replicate a bioinformatics pipeline."
      },
      {
        id: "quant-fin",
        name: "Quantitative Finance & FinTech",
        icon: "📊",
        tags: ["finance", "ai"],
        traits: { analytical: 96, creative: 42, building: 78, people: 55, theory: 84 },
        demand: "High & Lucrative",
        salaryBand: "$140k – $300k+",
        learningCurve: "Intense Probability + Speed",
        dayInLife: "Backtesting statistical signals, pricing risk models, and writing low-latency execution code.",
        starterSubjects: ["math", "economics"],
        first90Days: "Drill probability & stochastic intuition, analyze market datasets, and build a risk backtester."
      },
      {
        id: "design-hci",
        name: "Design Engineering & HCI",
        icon: "🎨",
        tags: ["design", "ai"],
        traits: { analytical: 58, creative: 95, building: 82, people: 84, theory: 48 },
        demand: "Strong (AI-native UX boom)",
        salaryBand: "$110k – $205k+",
        learningCurve: "Portfolio & Craft Heavy",
        dayInLife: "Prototyping fluid interfaces, running user studies, crafting motion systems, and shipping frontend code.",
        starterSubjects: ["design", "cs-ai"],
        first90Days: "Build 3 interactive UI prototypes with custom motion, document case studies, and test with real users."
      },
      {
        id: "robotics",
        name: "Robotics & Autonomous Systems",
        icon: "🦾",
        tags: ["hardware", "ai"],
        traits: { analytical: 88, creative: 62, building: 95, people: 45, theory: 80 },
        demand: "Rapidly Expanding",
        salaryBand: "$120k – $220k+",
        learningCurve: "Math + Physics + Embedded",
        dayInLife: "Sensor fusion, SLAM navigation, control loops, and testing physical prototypes in simulation and hardware.",
        starterSubjects: ["physics", "cs-ai"],
        first90Days: "Review linear algebra & kinematics, simulate a control loop, and build an embedded microcontroller project."
      },
      {
        id: "cyber-cloud",
        name: "Cybersecurity & Cloud Architecture",
        icon: "🛡️",
        tags: ["ai", "hardware"],
        traits: { analytical: 84, creative: 52, building: 88, people: 58, theory: 68 },
        demand: "Mission-Critical Demand",
        salaryBand: "$115k – $215k+",
        learningCurve: "Systems & Networking Depth",
        dayInLife: "Threat modeling, hardening distributed infrastructure, automating zero-trust audits, and incident response.",
        starterSubjects: ["cs-ai"],
        first90Days: "Master Linux, networking protocols, cloud IAM, and practice Capture-the-Flag security labs."
      },
      {
        id: "product-mgmt",
        name: "AI Product Strategy & Venture",
        icon: "🚀",
        tags: ["finance", "design", "policy"],
        traits: { analytical: 72, creative: 76, building: 68, people: 94, theory: 52 },
        demand: "High Leverage Leadership",
        salaryBand: "$125k – $235k+",
        learningCurve: "Cross-Functional Execution",
        dayInLife: "Synthesizing user pain points, prioritizing roadmaps, analyzing unit economics, and aligning engineering & design.",
        starterSubjects: ["economics", "design"],
        first90Days: "Teardown 5 top products, launch a small MVP with users, and master retention/funnel metrics."
      },
      {
        id: "ai-policy",
        name: "Tech Law, Bioethics & AI Policy",
        icon: "⚖️",
        tags: ["policy", "bio", "ai"],
        traits: { analytical: 76, creative: 64, building: 40, people: 90, theory: 82 },
        demand: "Emerging Strategic Niche",
        salaryBand: "$105k – $195k+",
        learningCurve: "Writing + Technical Literacy",
        dayInLife: "Drafting AI governance frameworks, evaluating algorithmic fairness, and advising regulators or labs.",
        starterSubjects: ["economics", "cs-ai"],
        first90Days: "Study major AI safety & governance standards, write 3 policy briefs, and understand model evaluation limits."
      }
    ],

    routineProtocols: {
      scholar: {
        id: "scholar",
        name: "Scholar Protocol",
        description: "Morning anchor + deep cognitive sprint + spaced recall + evening shutdown.",
        habits: [
          {
            id: "h_sch_1",
            text: "Sunlight + 500ml water before screens",
            time: "07:10",
            duration: 20,
            days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"],
            phase: "morning",
            subjectId: "",
            streak: 7,
            done: true
          },
          {
            id: "h_sch_2",
            text: "Deep Study Block on #1 Priority Subject",
            time: "08:30",
            duration: 90,
            days: ["Mon", "Tue", "Wed", "Thu", "Fri"],
            phase: "morning",
            subjectId: "cs-ai",
            streak: 5,
            done: false
          },
          {
            id: "h_sch_3",
            text: "Active Recall / Flashcards (No notes allowed)",
            time: "16:30",
            duration: 25,
            days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat"],
            phase: "afternoon",
            subjectId: "math",
            streak: 6,
            done: false
          },
          {
            id: "h_sch_4",
            text: "Brisk walk or mobility reset",
            time: "18:00",
            duration: 25,
            days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"],
            phase: "evening",
            subjectId: "",
            streak: 4,
            done: false
          },
          {
            id: "h_sch_5",
            text: "Evening 3-line Shutdown & Tomorrow's 1st Task",
            time: "21:45",
            duration: 20,
            days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"],
            phase: "night",
            subjectId: "",
            streak: 7,
            done: false
          }
        ]
      },
      athlete: {
        id: "athlete",
        name: "High-Energy Maker",
        description: "Fast activation, twin build sprints, hydration checks & digital sunset.",
        habits: [
          { id: "h_ath_1", text: "Morning movement / cold splash activation", time: "06:45", duration: 25, days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], phase: "morning", subjectId: "", streak: 6, done: true },
          { id: "h_ath_2", text: "Sprint Building Session #1", time: "08:30", duration: 50, days: ["Mon", "Tue", "Wed", "Thu", "Fri"], phase: "morning", subjectId: "cs-ai", streak: 4, done: false },
          { id: "h_ath_3", text: "Protein + Hydration mid-day check", time: "13:00", duration: 15, days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], phase: "afternoon", subjectId: "", streak: 5, done: false },
          { id: "h_ath_4", text: "Skill drill / mock problem set", time: "17:00", duration: 45, days: ["Mon", "Tue", "Wed", "Thu", "Fri"], phase: "evening", subjectId: "math", streak: 3, done: false },
          { id: "h_ath_5", text: "Screens off 45m before sleep", time: "21:45", duration: 45, days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], phase: "night", subjectId: "", streak: 4, done: false }
        ]
      },
      calm: {
        id: "calm",
        name: "Calm Mindful Flow",
        description: "Gentle breathing, single-tab reading, restorative pauses & reflective journaling.",
        habits: [
          { id: "h_clm_1", text: "Box Breathing + Intention setting", time: "07:30", duration: 15, days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], phase: "morning", subjectId: "", streak: 8, done: true },
          { id: "h_clm_2", text: "Single-tab focused reading", time: "09:30", duration: 45, days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat"], phase: "morning", subjectId: "design", streak: 6, done: false },
          { id: "h_clm_3", text: "Mid-afternoon eyes-off-screen tea break", time: "15:30", duration: 20, days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], phase: "afternoon", subjectId: "", streak: 5, done: false },
          { id: "h_clm_4", text: "Reflective journal note on one thing learned", time: "21:15", duration: 20, days: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], phase: "night", subjectId: "", streak: 7, done: false }
        ]
      }
    },

    badges: [
      { id: "planner", label: "🗓️ Day Architect", req: "Generate an AI Day Plan" },
      { id: "scholar", label: "◈ Roadmap Climber", req: "Complete 3+ subject milestones" },
      { id: "mentor", label: "❖ Mentee Spark", req: "Consult a Specialist Mentor" },
      { id: "finder", label: "✧ Path Aligned", req: "Run AI Field Discovery" },
      { id: "focus", label: "◎ Deep Worker", req: "Complete a Focus Timer or Habit" },
      { id: "earner", label: "₹ Skill Earner", req: "Claim a Micro-Bounty or Publish a Pack" }
    ],

    subscriptionPlans: [
      {
        id: "trial",
        name: "7-Day Free Trial",
        priceINR: 0,
        period: "7 days",
        badge: "START FREE",
        highlights: [
          "1 Week 100% Free — Full Pro Access",
          "No card lock · Instant activation",
          "Bio-Sync Autopilot & Future-Self Simulator",
          "Study-to-Earn ₹ Cashback Wallet"
        ]
      },
      {
        id: "pro99",
        name: "Astra Pro",
        priceINR: 99,
        period: "month",
        badge: "MOST POPULAR",
        highlights: [
          "Only ₹99/month (₹3.3/day)",
          "Unlimited Custom Subjects, Routines & Mentors",
          "Live AI Oral Viva Stress-Test Arena",
          "Skill-to-Income Bounties + 100% Streak Cashback"
        ]
      },
      {
        id: "creator249",
        name: "Creator & Income Elite",
        priceINR: 249,
        period: "month",
        badge: "EARN 80% SHARE",
        highlights: [
          "Everything in ₹99 Pro included",
          "Publish & Sell Custom Routine/Subject Packs",
          "AI Freelance Cold-Pitch & Portfolio Builder",
          "Priority Payouts & Accountability Escrow 2×"
        ]
      }
    ],

    defaultBilling: {
      planId: "trial",
      status: "trial",
      trialStartedAt: null,
      trialEndsAt: null,
      nextBillingAt: null,
      paymentMethod: "UPI / Direct QR",
      upiId: "",
      merchantUpi: {
        upiId: "rajnishgupta3969-1@okaxis",
        payeeName: "Rajnish Gupta",
        connected: true,
        updatedAt: "2026-12-13T00:49:45+05:30"
      },
      receivedPayments: [],
      invoices: []
    },

    defaultEarning: {
      walletBalanceINR: 25,
      totalEarnedINR: 25,
      astraCoins: 120,
      cashbackTowardProINR: 25,
      energyBattery: 78,
      energyMood: "sharp",
      contracts: [
        {
          id: "cnt_1",
          title: "Complete 2 Deep Study Blocks before 21:00",
          rewardINR: 20,
          penaltyCoins: 30,
          status: "active",
          createdAt: null
        }
      ],
      bounties: [
        {
          id: "bnt_ai_audit",
          title: "Build a Mini AI Prompt / Automation Workflow for a Local Shop",
          subjectId: "cs-ai",
          estPayINR: 2500,
          rewardBonusINR: 30,
          difficulty: "Intermediate",
          timeNeeded: "4 hrs",
          deliverable: "1 working script + 3-bullet ROI demo",
          claimed: false,
          completed: false
        },
        {
          id: "bnt_ux_teardown",
          title: "3-Screen Mobile UI Redesign & Usability Audit Case Study",
          subjectId: "design",
          estPayINR: 1800,
          rewardBonusINR: 25,
          difficulty: "Beginner-Friendly",
          timeNeeded: "3 hrs",
          deliverable: "Before/After Figma/HTML screen + 5 friction fixes",
          claimed: false,
          completed: false
        },
        {
          id: "bnt_quant_sheet",
          title: "Unit Economics & Break-Even Calculator Sheet for Creators",
          subjectId: "economics",
          estPayINR: 1500,
          rewardBonusINR: 20,
          difficulty: "Beginner-Friendly",
          timeNeeded: "2.5 hrs",
          deliverable: "Interactive spreadsheet + pricing sensitivity chart",
          claimed: false,
          completed: false
        },
        {
          id: "bnt_math_viz",
          title: "Interactive Linear Algebra / Bayes Concept Visual Explainer",
          subjectId: "math",
          estPayINR: 2200,
          rewardBonusINR: 25,
          difficulty: "Intermediate",
          timeNeeded: "3.5 hrs",
          deliverable: "1-page visual note + 5 practice problems",
          claimed: false,
          completed: false
        }
      ],
      marketplacePacks: [
        {
          id: "pack_1",
          title: "6 AM Topper Deep-Work + Graph Algo Sprint",
          author: "Astra Community",
          priceINR: 99,
          sales: 14,
          earningsINR: 1108,
          type: "Routine + Subject Pack",
          isMine: false
        }
      ],
      transactions: [
        { id: "tx_init", label: "Welcome 7-Day Trial Bonus", amountINR: 25, type: "credit", ts: null }
      ],
      vivaHistory: []
    }
  };

  // Backward compat alias for routineTemplates
  ASTRA_DATA.routineTemplates = {
    scholar: ASTRA_DATA.routineProtocols.scholar.habits,
    athlete: ASTRA_DATA.routineProtocols.athlete.habits,
    calm: ASTRA_DATA.routineProtocols.calm.habits
  };

  if (typeof module !== "undefined" && module.exports) {
    module.exports = ASTRA_DATA;
  }
  if (root) {
    root.ASTRA_DATA = ASTRA_DATA;
  }
})(typeof window !== "undefined" ? window : globalThis);
