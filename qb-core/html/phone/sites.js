// Fake in-game websites for the Internet app. Add your own site to SITES below.
// Links between pages: <a data-go="address">text</a>

const SITES = {
    "lcdaily.lc": {
        name: "LC Daily",
        icon: "📰",
        color: "#b3202a",
        tagline: "News from every borough",
        render: () => `
            <div class="card"><h3>Bridge repairs cause rush-hour chaos</h3>
            Drivers heading into the city faced delays of up to an hour this morning as crews closed two lanes for
            emergency repairs. The city says work will continue through the week.</div>
            <div class="card"><h3>Local diner wins "Best Breakfast" award</h3>
            A small family-run diner took home the top prize at this year's food awards. The owners say the secret
            is "lots of butter and no shortcuts".</div>
            <div class="card"><h3>Police step up patrols downtown</h3>
            Following a string of car thefts, the police department announced extra patrols during the night.
            Residents are asked to report anything suspicious.</div>
            <p class="muted">Want to work for us? See <a data-go="jobline.lc">JobLine</a>.</p>`,
    },

    "automart.lc": {
        name: "AutoMart",
        icon: "🚗",
        color: "#1f6f43",
        tagline: "New & used cars - best prices in town",
        render: () => {
            const cars = [
                ["Compact hatchback", "Cheap to run, easy to park", 9500],
                ["Family sedan", "Four doors, big trunk", 16000],
                ["Sports coupe", "Fast, loud, two seats", 54000],
                ["Pickup truck", "For work and weekends", 22000],
                ["Luxury saloon", "Leather seats, smooth ride", 78000],
            ];
            return cars.map(([n, d, p]) => `
                <div class="card"><b>${n}</b><br><span class="muted">${d}</span><br>
                <span class="price">$${p.toLocaleString()}</span></div>`).join("") +
                `<p class="muted">Visit our showroom in person to buy. Prices may change.</p>`;
        },
    },

    "jobline.lc": {
        name: "JobLine",
        icon: "💼",
        color: "#2f5fb3",
        tagline: "Find work in the city",
        render: () => {
            const jobs = [
                ["Taxi driver", "Drive people around town. Own license required.", "$$"],
                ["Delivery driver", "Bring packages to shops across the city.", "$$"],
                ["Mechanic", "Fix and tune cars at a local garage.", "$$$"],
                ["Police officer", "Apply at any police station.", "$$$"],
                ["Paramedic", "Save lives. Training provided.", "$$$"],
            ];
            return `<div class="card job-real"><b>🏦 Bank of Liberty</b> <span class="price">$$$</span><br>
                <span class="muted">Cashiers, accountants, customer helpers and security guards wanted.
                Your application goes straight to the bank manager.</span>
                <button class="btn full" style="margin-top:8px" data-action="jobApply" data-job="bank">Apply online</button></div>` +
                jobs.map(([n, d, p]) => `
                <div class="card"><b>${n}</b> <span class="price">${p}</span><br><span class="muted">${d}</span></div>`).join("");
        },
    },

    "skycast.lc": {
        name: "SkyCast",
        icon: "⛅",
        color: "#3a8dc4",
        tagline: "Weather for the city",
        render: () => {
            const days = ["Today", "Tomorrow", "Day after"];
            const kinds = ["☀️ Sunny", "⛅ Cloudy", "🌧️ Rain", "🌫️ Fog", "⛈️ Storms"];
            // pseudo-random but stable for the current day
            const seed = new Date().getDate();
            return days.map((d, i) => {
                const k = kinds[(seed + i * 3) % kinds.length];
                const t = 8 + ((seed * 7 + i * 5) % 18);
                return `<div class="card"><b>${d}</b><br>${k} &nbsp; ${t}°C</div>`;
            }).join("");
        },
    },
};
