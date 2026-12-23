import packageJson from "../../package.json";

const currentYear = new Date().getFullYear();

export const APP_CONFIG = {
  name: "MANTIS",
  version: packageJson.version,
  copyright: `© ${currentYear}, MANTIS.`,
  meta: {
    title: "MANTIS — Autonomous Penetration Testing Console",
    description: "LLM-powered autonomous penetration testing system console",
  },
};
